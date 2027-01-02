# QuickDesk desktop file browser

Open **File Manager** from the remote session's tools menu. The entry is shown
only when the paired native components negotiate file-browser support and the
session permits file transfer. Older hosts keep the original upload and download
entry points. The desktop file manager does not automate the host's file picker
or use the optional skill host.

Both panes open in `C:\Downloads`, which the Windows installer creates and keeps
on uninstall. The view gets there by following the listed drive and folder; a
computer without the folder opens at `C:\`, one without a C: drive at its roots.

## Windows acceptance

- Use paired Windows Remoting builds with native file-browser support. The
  stock Remoting v1.0.4 dependency is intentionally unchanged and does not
  expose the new entry. The first Windows candidate uses Remoting source
  `692e060da6` and Desktop source `9b796ff`.
- Use disposable test files and an authenticated test session with file transfer
  enabled. Open File Manager, select a nested destination, and transfer files
  both ways. Compare file contents, include an empty file, and verify that
  receiving a duplicate name does not overwrite the existing file.
- The Windows host lists up to 1,024 entries per directory and flags truncated
  results. This version does not provide paging, deletion or resume.
- The desktop UI has mock coverage and the native file path has local WebRTC
  coverage. These are separate from verification with the full client and a
  separately running host. Web continues to use its existing file manager and
  requires an explicit browser-selected local folder for direct batch saves.

## Folders, new folder and rename

The native programs can only list a folder and copy one file. The rest is done by
the two Qt apps:

- `FolderTransfer` walks a tree one folder at a time and puts its files in
  `FileTransferQueue`. The host knows only the IDs of the folder it listed last,
  so a folder's files are copied before the next folder is listed, and the
  window lists its folder again at the end.
- New folder and rename on the host go over the skill bridge as
  `{"type":"fileManager","operation":"check"|"createFolder"|"rename","parent","name","newName","numbered"}`
  and are answered by `SkillHostManager` with `fileManagerResult`. They don't
  need the skill host and follow the `file_transfer` switch, not `ai_tools`. A
  host that doesn't answer "check" with `ok` is too old: receiving folders still
  works, the rest is switched off with a hint.
- The path in `parent` is put together from the names on the way from the
  drives. `FileOperations` accepts only existing folders on a local drive and one
  plain name, and never replaces anything.

`test/file-transfer/file_manager_test.cpp` runs both apps' managers against each
other; only the native programs are played by the test.

## Existing transport

QuickDesk Qt issues native-messaging upload with one source file and download
with a local save directory. Chromium Remoting's download RequestTransfer
contains no file selector; the host's file reader asks the person on the host
to choose a file. Its upload writer accepts a filename and writes to its
default directory. On Windows this host filesystem work crosses the desktop
session Mojo boundary. The Qt view alone cannot choose a remote path.

## Adapter contract

- In a permitted file-transfer session, present the host's filesystem roots
  as visible to the signed-in desktop user. Do directory listing and file I/O
  with that user's OS permissions in the desktop process, not with service
  account privileges. Do not replace the old picker when there is no signed-in
  desktop user or the peer has not negotiated the new capability.
- Bind directory/file handles and their results to the currently authenticated
  connection generation. Close, revoke and reconnect invalidate them.
- The browser receives only listing data with request and connection identity,
  not filesystem access or credential handling. Upload and download are explicit
  actions with a fixed set of regular files and a displayed destination.
- The final writer, not the UI, must choose a non-overwriting name atomically.
  Gate all native features on a separate negotiated capability, and retain the
  existing transfer entry points for old peers, including Web and mobile.
- Targeted integration checks need a disposable host/client pair. Cover old-peer
  fallback, changed directory during dispatch, revoked permission, disconnect,
  concurrent same-name writes and byte-for-byte transfer in both directions.

The UI mock proves navigation, selection, stable destinations and stale-reply
handling only. It does not prove host access, writing or collision behavior.

## Native implementation order

1. Negotiate a distinct file-browser version on the existing authenticated
   session, only when the service can perform I/O as the current desktop user.
   Add list-roots and list-directory request/reply handling to the desktop file
   operations IPC. Return stable handles and display names separately; bound
   each response and report directory-access errors, not empty success.
2. Reuse the existing binary transfer pipe for each selected regular file.
   For upload, pass the bound destination directory separately from the
   filename. For download, pass one bound file and preserve the local
   destination captured when the batch was enqueued. Do not reinterpret either
   field as a shell command or delegate file-browser access to generic skills.
3. Preserve native receive confirmation. Reserve a collision-free filename
   on the receiving user account and publish the complete temporary file
   without replacing an existing destination. Return the saved display name.
   When the stream drops before confirmation, mark delivery unconfirmed and
   do not automatically submit it again.
4. Wire the browser into the existing Qt session tools only after both native
   endpoints negotiate support. Keep the original controls and unchanged wire
   behavior for older peers. Reuse the same native contract for other control
   clients when their product surfaces adopt remote browsing.
