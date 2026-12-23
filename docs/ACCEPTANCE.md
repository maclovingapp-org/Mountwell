# Acceptance journeys and measurements

Status on 13 Nov 2026, Mac with M5 Pro and 48 GB, macOS 27.2, Xcode 27.2. Not measured on the low-spec
reference Mac (base M1, 8 GB).

## What ran, and how

| Journey | Through the sync engine, real local servers | Through Finder (File Provider system) |
|---|---|---|
| 1. Add one connection of each kind; each appears in Finder | Engine browses, creates and lists on S3, WebDAV and SFTP: **passed** | App added all three domains; `~/Library/CloudStorage/Mountwell-LocalS3`, `-LocalWebDAV`, `-LocalSFTP` exist. Browsing them waits for the owner to turn the locations on (`enabled: no`) |
| 2. Open, edit, save in place; remote copy changed, checksum matches | **Passed** on all three (SHA-256 of the server copy equals the edited file) | Not run: needs the locations on |
| 3. Copy a 2 GB file in, watch progress, interrupt the network, recover | **Passed** with 200 MB on S3: the connection drops 3 MB into the 7th part; status turns blocked; the retry resumes from part 7 (not from zero) and the checksum matches. 300 MB round trips on all three backends with flat memory | Not run: needs the locations on. 2 GB not run in the engine test to keep the suite under a minute; the code path is the same multipart loop |
| 4. Change the same file on both sides; two files, not one loss | **Passed** on all three: the server's version keeps the name, this Mac's is `plan (conflict from Test Mac, …).md` | Not run |
| 5. Pin a folder, go offline, open its files; unpin, space freed; remove a connection cleanly | **Passed**: a folder seen before lists offline from the database, nothing is removed by the failed listing, pinned files are excluded from eviction until unpinned | Not run. Removing a connection: implemented (asks about unsent files); not exercised against a live domain |

Commands: `script/test.sh` runs everything below; `script/acceptance.sh` sets up the Finder-level run.

## Automated tests (all passing)

- `MountwellCoreTests` (44): paths, listing diffs (adds, updates, renames by ETag and file ID, stale listings
  never remove fresh writes), item database (stable IDs, folder rename rewrites children, deletions logged,
  change paging, pinning inheritance, newer schema refused, upload sessions, 10,000 items), conflict names,
  cache eviction, refresh coalescing and concurrency bounds, versioned files (newer refused untouched, damaged set
  aside), status board, connection form validation, and the engine journeys against a local folder.
- `MountwellTransportsTests` (16): SigV4 against Amazon's published examples, WebDAV multistatus parsing (a
  Nextcloud fixture), and against the local servers: every operation on all three backends, 300 MB streaming,
  10,000-item folders, S3 paging over 2,500 objects, S3 resume after a dropped connection, wrong credentials,
  SFTP host key trust, unreachable servers, and the four engine journeys above.
- `MountwellAppTests` (6): every text colour 4.5:1 and every outline, focus ring and marker 3:1 on every surface in
  light, dark and both increased-contrast modes; Manrope loads at every weight; every glyph fits its grid.

## Finder-level run (for the owner, after turning the locations on)

1. `script/acceptance.sh` (starts the servers, launches the Debug app with the three local connections).
2. Turn on Mountwell's locations in System Settings › General › Login Items & Extensions.
3. In Finder: open Local WebDAV › Shared › readme.txt in TextEdit, change it, save. The server copy is in
   `~/Library/Caches/mountwell-test-servers/dav/Shared/readme.txt`.
4. Copy a large file into Local S3 and watch the progress in Finder and in the menu bar panel. To simulate the
   network dropping: `curl "http://127.0.0.1:19400/__control/fail-after?bytes=50000000&skip=3"` before copying.
5. For a conflict: open a file, change the server copy (for SFTP:
   `~/Library/Caches/mountwell-test-servers/sftp-root/…`), then save your local edit. Both files appear.
6. Control-click a folder › Keep Downloaded; `script/test-servers.sh stop`; open its files (they open); restart
   the servers; Stop Keeping Downloaded, then Remove Download; the space goes down in the panel.
7. Remove a connection from the Connections window.

## Measurements

| Target | Result | How |
|---|---|---|
| A folder of 10,000 items lists without beach balls | Listing 10,000 items: WebDAV 0.97 s, SFTP 0.23 s; recording them in the database 0.25 s; paging them to Finder 500 at a time from the database is under 0.1 s in total. Listing runs off the main thread in the extension. | Integration and unit tests |
| Opening a 1 GB file starts streaming at once where supported | The extension implements partial content fetching (range reads with 8 MB read-ahead) on all three backends; range downloads are tested. Not measured through Finder. | Code and range tests |
| Extension memory under 150 MB under load | The engine's memory grew by 62 MB (S3, 16 MB parts) / 7 MB (WebDAV) / 1 MB (SFTP) during a 300 MB upload and download, in the test process. Not measured in the extension process itself (needs the locations on). | Integration test with `task_vm_info` |
| No listing storm | At most 2 listings at once per connection, concurrent requests for one folder join one listing, a folder isn't listed again within 15 s, the working set refresh is capped at 20 folders every 5 minutes. | Scheduler tests |
| Cold launch | 366 to 442 ms from process start to the end of launching (Release; a first launch after a build 1.07 s). | `MOUNTWELL_MEASURE_LAUNCH=1` |
| Idle CPU | 0.0 % over 30 s idle, menu bar only (Release). | `ps` samples every 5 s |
| Memory | 83 MB resident, idle, menu bar only (Release). | `ps` |
