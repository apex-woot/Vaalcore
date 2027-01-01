# How it works

Technical notes for contributors. For installing and using it, see the [README](../README.md).

## Getting into the game

Path of Exile 2 is a hardened-runtime app, so its code pages can't be written, but macOS lets a library listed in
`DYLD_INSERT_LIBRARIES` load into it. Steam's launch option for the game is `"<launcher>" %command%`, and on macOS
`%command%` is the game's `.app` bundle. `scripts/launch.zsh` starts that bundle the normal macOS way (`open -W -n -a
<app> --env DYLD_INSERT_LIBRARIES=… --args …`), so the game comes up as the active app and its fullscreen setting
applies. It also passes on Steam's own variables (`Steam*`, `STEAM*`) and `SDL_*`, and waits until the game quits, so
Steam sees it running. Only the one config height described under Notch fullscreen size changes, and only when that
switch is on.

Steam starts a launch option's command preferring Intel code (it asks for x86_64 first, then arm64). A script there
would run its shell under Rosetta, which macOS 27 doesn't install by default, and Steam then says "Failed to start
process for this game: OS Error 0". So the file on the launch option, `launch.sh`, is `scripts/launch.c`: a small
program built for Apple Silicon only, which runs natively and runs the launcher script, `launch.zsh`, beside it. It
keeps the name `launch.sh` so the launch option and older versions of either app see the same launcher as before.
Installing either app takes the launch option over from the other app's older script launcher.

The library's constructor (`src/main.m`) does nothing unless the host's bundle id is `com.GGG.PathOfExile2`. If the
library gets loaded twice, the first copy works and the second returns. The first copy removes its own entry from
`DYLD_INSERT_LIBRARIES` (and only that entry, so Steam's overlay stays), so processes the game starts don't inherit
it.

The standalone client restarts itself after an update: it opens the new copy through `NSWorkspace`, and that copy
replaces the installed app and opens it. The library swaps that `NSWorkspace` method and, only when the app being opened
has the game's bundle id, adds itself back to `DYLD_INSERT_LIBRARIES`. This has not been seen working across a real game
update yet.

### Sharing the launch option with PoE2 Mac Controller

Steam allows one launch option per game, but both projects need it. So the launcher is the same file in both projects
(and the module that edits the launch option, `app/SharedLaunch.*`, is copied byte for byte; `make shared-check` fails if
the copies drift). Each project has a folder under `~/Library/Application Support/`:

| Project | Folder | Files |
|---|---|---|
| Controller | `poe2-mac-controller/` | `launch.sh`, `launch.zsh`, `libpoe2controller.dylib`, `peer`, `settings.json` |
| Boost | `poe2-mac-boost/` | `launch.sh`, `launch.zsh`, `libpoe2boost.dylib`, `peer`, `settings.json` |

The folder a launcher sits in is the **host**: its library is always loaded. The other project is the **peer**: its
library is added when its folder has a library and a `peer` file. The `peer` file holds one integer, the shared-launch
protocol version, and its presence means "this install follows these rules". So whichever launcher is on Steam's line
loads both libraries. Each launcher builds the list itself from the files on disk, because macOS strips `DYLD_*`
variables when one script starts another, so a list passed between launchers wouldn't arrive. Settings never travel on
the launch line: each library reads its own `settings.json` when it starts.

The host rules decide what the installers do with the line. *X* is the project being installed or removed, *Y* the other:

| Steam line now | Install or reinstall X | Uninstall X |
|---|---|---|
| Launcher of neither project | X becomes host; the original line is saved | (nothing to do) |
| X is host | Update X's files only | Y installed: hand over (swap in Y's launcher, move the saved original line to Y). Y not installed: restore the original line |
| Y is host | Update X's files only (Y's launcher loads X at the next start) | Remove X's files only |

Anything the user had on the line before either project (other tools' options) is kept around the launcher. The original
line is saved once, in the host's folder (`launch-previous.json`), and the last project out puts it back. Before
installing, if the other project's library is there without a `peer` file (Controller 0.1.2 or older), the installer
refuses: "Update PoE2 Mac Controller to 0.1.3 or later first, then install PoE2 Mac Boost." A launcher on the line whose
folder or script has been deleted by hand is reported; Install repairs it by making X host, and Uninstall X hands the
line to Y (if Y can host) or puts the line back without it, never leaving a launcher that doesn't exist. Steam's
`localconfig.vdf` is only edited while Steam is closed, after a backup, and the edit is checked to change nothing but the
launch option.

## Hooks

Boost hooks Metal and one CoreGraphics call. It never patches code.

- **Method swaps** (`src/hooks.m`). A Metal object's class is found at run time (from a throwaway device, queue and
  command buffer), and `method_setImplementation` replaces the method. The original is stored first, with a release
  store, before the replacement can be called, and the replacements load it with an acquire load. Metal's `new…`
  methods return +1 objects, so each hook and the type of its original is marked as returning retained: otherwise ARC
  would autorelease every result on the game's render threads, whose pools never drain.
- **GOT rebinding** (notch only, `src/notch.m`). `CGDisplayModeGetPixelHeight` is a C function, so the game's imported-symbol
  pointers (`__got`, `__la_symbol_ptr`) holding its address are rewritten to point at boost's version.
- **When they go in.** The notch fix runs at load, before the game reads its config. The small-passes device hooks
  (`newTextureWithDescriptor:` and the shader and pipeline creation methods) also go in at load, before the game makes its
  first textures and pipelines, because they have to see every one. The command-buffer, encoder and render-pass hooks
  (concurrent compute, small passes, pass merging) go in from the main queue a moment later, once the library can learn the classes from a Metal device.
  So do the diagnostics' hooks, among them ones that only count the calls the game makes a pipeline or a texture with, and time those for a pipeline. Layer scaling
  uses the one for pipelines.

## The boosts

**Concurrent compute** (`src/compute.m`). The game opens its compute encoders serial: each dispatch waits for the one
before. Its renderer already emits a memory barrier wherever a dispatch depends on an earlier one (the D3D12 UAV barrier
rule), so dispatches without a barrier between them can safely overlap. `computeCommandEncoder` and
`computeCommandEncoderWithDispatchType:` are swapped to ask for a concurrent encoder. Only encoders requested by the
game's own executable are changed: MetalFX and other frameworks rely on serial order inside theirs.

**Notch fullscreen size** (`src/notch.m`). macOS shows a fullscreen window only below the camera notch (2992×1878 on a
16" MacBook Pro), but the game's fullscreen size defaults to the whole panel (2992×1934). The game then renders,
upscales and post-processes rows nobody can see, and squeezes the result into the visible area with an extra resample
pass. At launch, if the config asks for fullscreen at a display's width and a height a little off (within 1/12 of the
panel height) what a fullscreen window gets there, boost rewrites the `resolution_height` line to the visible height, recording the original per display size
(`notch.json`) so that turning the switch off or uninstalling can put it back, but only where the config still holds
boost's value. The game also asks `CGDisplayModeGetPixelHeight` for the height whenever it re-enters fullscreen; for a
mode of a notched display that call returns the height a fullscreen window really gets at that mode (the notch is a fixed share of the panel), so every size in the game's resolution list renders at exactly the shape the screen shows. Game 1.0.1 added a size cap: it
asks `+[NSWindow contentRectForFrameRect:[screen visibleFrame] styleMask:]` with the fullscreen bit cleared, which takes
off a title bar (28 pt), the menu bar and a visible Dock, so a 2992×1878 config became 2992×1822, stretched and saved on
exit. For calls from the game's own code with a rect covering most of a screen, while the config asks for fullscreen,
boost answers with that screen's fullscreen area (all of it below the notch). The unmodified 1.0.1 game also drops to
the windowed size after leaving and re-entering fullscreen and saves it; that session keeps it, and the launch-time
correction puts it right at the next start.
About 20 seconds after launch (and every 15 seconds after that, up to 20 times, until the game is fullscreen), a check
compares the configured size with the window the game really got and, if the height is a row or two off, learns the
real height for the next launch. Displays without a notch get only the size-cap fix. Switching to fullscreen during a session: while windowed the game keeps its resolution setting at the window's size (1822 rows on a 16" MacBook Pro, because of the title bar) and keeps it when it goes fullscreen, so the picture is stretched and about 4% slower. The game switches modes through one entry of a table of function pointers in its data; boost takes over that entry, remembers the fullscreen resolution when the game leaves fullscreen, and puts it back (or, if the game started windowed, the whole screen below the notch) before the game applies the new mode. The addresses belong to a game build (see [Game builds](#game-builds)) and boost checks each of them first; on any other build this part stays off. Tested on a 16" MacBook Pro
only.

**Small passes as compute** (`src/shaderid.m`, `src/passes.m`, `src/p2c_kernels.metal`). On Apple GPUs a render pass
costs tens of microseconds however little it draws, a compute dispatch a few. The game spends about a hundred one-draw
fullscreen passes per frame on blur and mip chains with a handful of pixel shaders. Boost recognises 7 of them by a hash
of the shader library (taken as the game builds its libraries and pipelines), and has its own compute versions of
them. The kernels are independent reimplementations of standard post-processing math (blur, resample, depth-aware
upsample); they recognise the game's shaders by hash and contain none of the game's code. A pass whose pipeline runs one
of them is given a proxy encoder. If the pass turns out to be the usual fullscreen quad, the draw becomes a dispatch
(consecutive passes share one compute encoder); anything else makes the proxy open the real render pass and replay what it
recorded. A mip level or array slice is written through a texture view, which keeps its texture alive, so boost lets go of
views it hasn't used for 2 seconds, those of at most two textures at a time. Six kernels match the game's output bit for
bit; one is within 0.009.

**Pass merging** (`src/passes.m`). A render pass that loads every attachment the previous pass stored continues that
pass's encoder, so the two become one; `endEncoding` is deferred until it is clear whether the next pass continues it.
The same switch turns on command-buffer splitting: on the measured GPU, the 81st render pass of a command buffer
stalls it for about 0.7–0.9 ms, and the game puts about 120 passes in one. When a command buffer reaches 64 render passes
(small passes run as compute don't count, because compute encoders don't bring the stall on), its remaining work goes
into a fresh buffer on the same queue, and all the parts are committed back to back when the game commits, so the order
is kept.

Splitting has known limits, all of them only for a command buffer that is split:

- The game's own buffer is the first part, so its `status`, `error` and `GPUEndTime` describe only that part.
  `waitUntilCompleted` and the handlers do wait for the last one.
- A buffer reserved with `enqueue` can deadlock, because its later parts are queued behind buffers enqueued after it.
- A queue made for only a few command buffers can block when boost asks it for the next part.
- A residency set added after the second split does not reach the parts in the middle.

Of the calls behind these limits, a scan of one game build's binary (SHA-256 starting `69f7f335c0ba`) found only `status`
and `GPUEndTime` in use.

**Uploads** (`src/passes.m`, with small passes or pass merging on). Metal leaves each command buffer and encoder it returns
to the caller's autorelease pool. The game makes a command buffer for uploads, and a blit encoder in it, at the start of
almost every frame, before its renderer makes the frame's pool. Nothing drained them, so about 50 of each a second stayed in
memory until the game quit. Boost now makes the command buffers of the game's queue and their blit encoders in a pool of its
own and holds the last 16 of the two together. A new one takes the place of one the GPU has finished, or else of a committed
one, which Metal itself keeps until the GPU has finished it. If none is committed, the new one is left to the caller's
pool, as it would be without boost. Boost holds so few because a queue takes only 64 unfinished command buffers and then makes the game
wait for the next, and ones the game drops without committing count too. This relies on two things read in the game's code: at each of
the three places where it makes a command buffer it retains it at once, and it uses a blit encoder only until it ends it. The
label the game makes for each upload is a string of its own and still stays, some tens of bytes a frame.

The encoders and command buffers that boost makes for itself come from a pool of its own too. The game often draws outside any pool
that drains, and boost makes the encoder of a render pass at its first draw.

**Memory trim** (`src/pool.cpp`). The game copies textures to the GPU through 16 MB upload pages. When the GPU is done with a
page, the game puts it on a list of free pages and never releases it, so the list stays as long as the most a loading
screen ever needed. The buffers that change every frame, such as those of particles, go on the same list. The game gives a free
buffer to the next one that asks for the same options and no more than its length, whatever it was used for before. So a mesh of
200 KB can get a whole page, and keeps it as long as it is loaded.

Boost looks at the list after each of the game's commits, about 10 times a frame:

- It takes every upload page off the list: each free buffer of exactly 16 MB with options 0. It holds up to 8 of them, 128 MB. When
  the game's pool makes a new buffer of exactly that size with options 0, boost gives it one of those instead. Any other
  buffer gets memory of its own size. A page that nobody took for a minute goes, and so does every page above the 8.
- It lets go of larger free buffers with options 0 at once. They were made for one large upload, and a small mesh would keep them as well.
- Every 10 seconds it lets go of other free buffers that stayed on the list for a minute, the largest first. Those with options 0
  go only as long as 64 MB of free buffers are left. Those with other options are the game's private ones, and nothing in its
  code takes them from the list again, except a new arena for uniforms while one switch of its renderer is on. Buffers
  under 64 KB stay. Boost knows how long each one stayed from the order of the list, because the game puts a buffer back at the end.

At most 8 buffers go at a time, and at most 256 MB wait for their release, unless one buffer alone is larger. The rest stay on the
list, where the game can still take them.

The commits are of uploads (one place in the game's code), of a frame's command lists (two) and of its present method (four). Pages
come back to the list on another thread, soon after a frame begins. The commits after that are early enough to take most of them before the
next meshes ask for a buffer. A mesh that asks between a page's return and the next commit still gets the page. A look at each new
buffer would not change that: the game calls Metal for one only after it found nothing on the list.

If the game needs more later, it makes new ones, as it did the first time. That takes about 1.1 ms for 16 MB on an M4 Pro, with the
first write to all of it.

This is the one part that changes the game's own memory: it takes entries off that list, under the game's own lock, and
drops the game's reference to each, as the game does with a buffer it no longer needs. These rules keep it safe:

- It runs only when the SHA-256 of the executable is that of a build whose code was read and whose row has the addresses (see
  [Game builds](#game-builds)): now the one starting `69f7f335c0ba`. On any other build it logs one line and stays off.
- It looks at the list only inside those seven commits, where the game's code uses the renderer right after the call. So the
  renderer is there, and with it the list. Boost also holds a reference to the pool while it looks.
- It never waits for a lock: if another thread has the one it needs, it skips that look, or lets the game make a new buffer.
- The game puts a page on the list only when the GPU is done with it, and may hand it out again at once. Boost
  takes pages from nowhere else, so one it gives back is as free as one from the list. A page has one owner at any time: the list,
  boost, or who asked for it.
- It gives a page only to the one place in the game's code that makes the pool's buffers. The game also makes textures
  that the CPU reads in buffers of 16 MB, and those may count on memory that is all zeros.
- It checks each pointer, the size of the list and every entry before it uses them. Before it takes one, it checks that the
  buffer has the game's own kind of reference count and no other owner. The first check that fails turns it off until the
  game restarts, with a line in the log.
- The release comes 10 seconds later on a background thread, so the GPU has long finished. Metal also keeps a buffer that a
  command buffer still uses. Once the game exits, boost releases nothing more.

**MetalFX** (`src/metal.m`, always on). The game calls MetalFX's `encodeToCommandBuffer:` on worker threads that have no
autorelease pool, so what MetalFX leaves to the caller's pool stays until the game quits: a blit encoder for every upscale
at the least. Boost runs the call in a pool of its own, for every MetalFX class that has the method. The method returns
nothing, so nothing in that pool is the game's.

**Layer scaling** (`src/diag.m`, off unless `layer_scaling` is `true` in `settings.json`). When the game is fullscreen at less than the
window's full size, it draws the frame into a texture of its own, and its last pass scales that up to every pixel of the screen with a
9-tap Catmull-Rom shader. With this on, boost answers the game's request for the pipeline of that pass (vertex
function `BackBufferScaleVS`, fragment function `BackBufferCatmullRomPS`) with an error, as Metal would if the shader didn't
build. The game has its own way to go on after that. It logs the error, drops that one frame, and from then on draws straight into a drawable
of its own resolution, which macOS scales to the screen. The picture gets a little softer. How much GPU time it saves
hasn't been measured yet. What the code of the build starting `69f7f335c0ba` does then:

- The game remembers the failure as long as it keeps the same swap chain (its set of screen buffers). A change of resolution, window mode or HDR keeps
  it, so the pass isn't tried again. A new swap chain asks once more, gets the same answer and drops one more frame.
- The mouse position is worked out from the drawable's size when the game doesn't scale, as it is in a window.
- The drawable has the format and color space that the layer has, with HDR and without.
- The game takes the drawable at the start of the frame, as it does in a window. While it scales, it takes it at the end. So a
  wait for a free drawable moves to the start of the frame.
- Boost's notch fix goes by the size of the window, not of the drawable, so it isn't affected.

## Game builds

All that is tied to one build of the game is in one table, `src/builds.c`, with a row for each build: the SHA-256 of its executable,
whether boost was tested with it, and the addresses that Memory trim, the log and the notch fix's mode switch need. The library hashes
the executable once at each start, off the main thread, and passes the row to the parts. Only the mode switch can't wait for the hash: it
compares the game's code with each row that has its values. A part without values in the row stays off, or leaves out what it can't
know, and the log says so.

Whether a build is tested only drives a warning, in the log and in the app, which uses the same table. All other switches work as set on
any build. An untested build gets "This game version might be supported (Untested)" in the app (a tested one: "This game version is supported"), and the log says
`game build <12 hex digits> hasn't been tested with boost yet; boosts run as set`. A build is marked as tested after checking it:
fps, an image comparison, and GPU memory across fullscreen toggles.

Validated so far:

| Steam build | Executable SHA-256 |
|---|---|
| 27491293 | `8fff9c9d857fdc6e8cf6221573c3f411ee5e28da15ddb700c1ea7076b57fb63d` |
| 27643583 (1.0.1) | `070c9433a14afdf6a26d4a66e3aa7f586052edf7414ce86cb1faa53cf3a673c3` |

**The mode switch in the build starting `69f7f335c0ba`.** Its row has no values for it, so it is off. They are known from the executable
alone, and **nobody has tried them in the game**: `set_mode` 0x857b14, `owner` 0x20733c4, `get_int` 0x20703d4 and `set_int` 0x2070e8c,
each 4 less than in build 27643583, and all else as in that row. Before they go in, try both ways into fullscreen. Coming back to it
should restore the size from before. After a start in a window, boost sets the whole screen below the notch, which can be far more pixels than
the player had set (4112x2582 on one Mac).

### After a game update

An update moves the game's code, so the new build needs a row of its own. Until it has one, Memory trim stays off.

1. Copy the new executable (`Contents/MacOS/Path of Exile 2` in the game's app) to a folder outside the repo, and run
   `python3 -I scripts/find_build.py <the copy>` in `boost/`. It needs only Python, on any system, and takes about 15 seconds. It searches
   the code for the patterns in `scripts/build_patterns.json` and prints the row for Memory trim and the log. If a pattern
   isn't there exactly once, it names that address and prints no row.
2. **Read the code before the row goes in.** A found address means only that the few instructions around it are the same. The script
   checks neither the layouts nor what the functions do, and Memory trim changes the game's memory by them. Compare with the last
   build that has a row:
   - the layouts at the top of `src/pool.cpp`, with the functions that use them. In the build starting `69f7f335c0ba` they are the search of the free
     list (0x35fbf84), the making of a buffer (0x35fc870) and its return to the list (0x35fcd7c), from the start of the executable;
   - the seven places that commit: the call is still `commit`, it is inside a method of the renderer, and the renderer is used after it;
   - the last release of a page: it still only releases the `MTLBuffer`.
3. Add the row to `src/builds.c`, without `.label` and `.tested`, and run `make test`. Then play, and look in the log for `memory trim on` without
   an `off until the game restarts` after it.
4. For an address that wasn't found, find its place by hand, starting from the same function in the last build. Then replace its pattern.

A pattern is 8 instructions as `value` or `value/mask`, in hex. Only the bits of the mask count. Left out are those that
change when code or data moves: the distances in `adrp` and branches, and the offsets in the `add` or load that completes an `adrp`. Offsets into
a struct stay in, so a changed layout there is seen. `at` is the instruction, counted from 0, whose address is wanted. With `"read": "adrp"` it is the
address that this `adrp` and the instruction after it lead to. Use as few instructions as match in one place only. Nothing else of the
game's code, and never its executable, goes into the repo.

The script doesn't look for the values of the mode switch.

## Diagnostics

Boost logs enough to diagnose a report from a Mac it was never tested on (`src/diag.m`), all into
`~/Library/Logs/poe2-mac-boost.log`. Nothing is sent anywhere.

- **At launch:** the Mac model, chip and core counts, memory and macOS version; Low Power Mode and thermal state; the GPU
  (name, core count, Apple GPU family, working-set size); every display (size in points and pixels, scale, notch height,
  maximum refresh rate); the game's version and build; boost's switches; which of these projects' libraries are loaded;
  and the game's graphics settings (the config's `[DISPLAY]` section only: `[LOGIN]` holds account details and is never read).
- **While the game runs:** each GPU error (the first 10, then every 100th), graphics-setting changes (checked every
  30 seconds), thermal-state and Low Power Mode changes, and display changes.
- **Every 5 minutes, and once 20 seconds after launch:** a health line: fps, frame times, GPU busy time and GPU time per
  frame, command buffers per frame, how often each part acted per frame (small passes, merged passes, concurrent compute
  encoders, command buffer splits), GPU errors, the game's memory footprint, thermal state; then the game window's size, mode and display, and
  the drawable's size. A session line with the same figures is logged when the game quits.

**Frame times.** A frame time is the time between two presents, taken when the frame is handed to the display system,
not when it appears on screen. Each health line has the median, the 99th percentile (1 frame in 100 took longer) and the
worst since the line before, to within 1%, and the number of hitches: frames that took over twice the median and over
25 ms. Times over 1 s are left out, because the game wasn't presenting then. For example `frame time median 14.4 / 99%
17.6 / worst 48.0 ms, 5 hitches`.

While another app is in front the game limits itself to 30 fps, so frames presented then are left out of these figures and
counted apart: `5 hitches (without 812 frames in the background)`. The fps figure covers all frames.

**The lines after the health line.** The render sizes and merges come from the 10 seconds before it, as does the
health line's GPU time.

- `24 frames over 50 ms: 10 made pipelines (35), 8 made textures (120), 5 read from disk (2300 pages), 3 decompressed
  memory (8000 pages), 6 none of these`: what else happened during the slow frames since the line before, on any thread
  of the game. A frame can count under several. Pages (16 KB) count from 64 in a frame, because a few are normal. The line
  is left out when no frame was that slow. Pipelines point to shader compiling, textures to reallocation, and pages to
  too little memory or to loading.
- `251 frames of 25 to 50 ms: 3 made pipelines (4), 60 made textures (200), ... 170 none of these; small buffers made: 1750 in these,
  90 in those over 50 ms, 17900 in all`: the same for the frames that were less slow. Small buffers are shared ones from 64 KB up to
  16 MB, as in the buffer pool line. About one a frame is normal, so they don't count as a cause.
- Both lines end with `; 812.0 ms in calls that made a pipeline, 640.0 of it on the thread that takes the drawables`: how long those calls took,
  added up over these frames. Only that thread's calls hold up the frame for sure. The others can run beside it, and several at a time. A call counts in
  the frame it ends in. It is long when Metal compiles the shader, and short when macOS has the result in its cache.
- `calls that made a pipeline since the last line: 3 over 5 ms, the longest 60.5 ms`: of all those calls, in late frames or not, on any thread.
- `small buffers made since the last line, by caller: Path of Exile 2+0x3630e50 x116000 9000.0 MB, ...; under 64 KB: ...`: the 4 calls
  that made the most small buffers, with their number and size, and the same for shared ones under 64 KB, which no other line counts.
  The place is where the call returns to, as an offset in the file. Up to 32 callers are counted. `table full` says how many buffers
  came from others.
- `265 frames over 25 ms waited for: CPU 150, GPU 100, drawable 15, unknown 0`: each late frame once, up to the last period of 10 seconds. See Late
  frames below.
- `from present to screen: median 21.3 / 99% 33.4 ms (598 frames, 2 never shown)`: from the call that presents a frame to the time macOS
  says it was on the screen, in the 10 seconds before the health line. It is the last part of the input delay: what the game
  takes from an input to the present is not in it.
- `render passes per frame: 4112x2580 x3.0, 1728x1084 x9.2, ...; drawable 4112x2580; merges prevented by a debug group
  1.0, by a residency set 0.0`: the sizes of the colour targets of real render passes, largest first, at most 8, after
  merging and without small passes run as compute. Then how often a debug group's push or pop, or a `useResidencySet`,
  came between two passes that would have become one without it.
- `memory: footprint 14.90 GB, compressed 2.10 GB, Metal 9.80 GB; boost keeps 76 textures (61.0 MB) for 76 views, command
  buffers: 26 alive, 26 with boost's state, 2 not committed, 3 on the GPU, small passes: 0 alive`: Metal is
  `currentAllocatedSize`. The rest is what boost keeps. Alive counts the game's command buffers that still exist, up to 16
  of them kept by boost (see Uploads in [The boosts](#the-boosts)). With boost's state counts the state that boost
  puts on each: more of those than command buffers would be boost's own leak. Not committed are those of them being
  encoded or dropped by the game, on the GPU are those committed and not completed. Numbers that grow from
  line to line are a leak.
- `footprint by use: graphics 4.73 GB; dirty and compressed by tag: IOAccelerator 4.70 GB, malloc 4.60 GB, no tag
  0.90 GB, ... (9120 regions in 70.0 ms)`: the graphics memory macOS charges the game for, then the 6 largest kinds of memory by the tag of their
  region, as `vmmap` shows them. No tag is memory the game maps itself. Memory shared with the GPU can count in more than one
  region, so the tags need not add up to the footprint. A background thread measures this, and the line says how long it took.
  It can hold up page faults of the game's threads, so the line comes with the first health line, and after that only when the game
  is in the background or 30 minutes after the last one.
- `malloc, with the change since the last line: 4.60 GB (+310.0 MB, +3010 bytes per frame) held, 4.10 GB (+290.0 MB, +2816 bytes per frame) of it in
  use by 9100000 blocks (counted in 2.6 ms)`: comes with the line above. Held is what malloc's memory takes, as above. In use is what
  the game, its libraries and boost have allocated and not freed. If both grow by the same, something keeps its memory. If only held
  grows, it is free space between blocks. Counting makes every thread's malloc wait, so it happens only here.
- `the game's own count of what it has allocated, with the change since the last line: 3.10 GB (+42.0 MB, +2447 bytes per frame)`: in every
  health line's set, only in a build that Memory trim is made for, and with it on. The game counts what goes through its own allocator, so this
  costs one read. If malloc's memory in use grows and this doesn't, the memory belongs to a library, macOS or boost.
- `the game's GPU memory, with the change since the last line and the mean age: 5200 textures 3.10 GB (+0.40, 12.0 min), 900
  buffers 1.20 GB (+0.02, 25.0 min), 12 heaps 0.50 GB (+0.00, 30.1 min), 0.20 GB of it used by 900 buffers and textures`:
  the textures, buffers and heaps that exist, counted as they are made and as they go. Those made in a heap count as part
  of the heap, and as what is used of it: a heap keeps its whole size while one of them lives. The calls counted are the
  ones the game's code makes, so what other calls make is missing: compare the sum with `Metal` in the memory line.
- `the largest: 2048x2048 format 70 x310 1650 MB (+210, 9.5 min old), buffers up to 64 MB x8 512 MB (+0, 30.0 min old), ...`
  and `grew the most: ...`: the 6 largest groups and the 6 that grew the most since the line before, from 8 MB. Textures
  are grouped by size and pixel format (the number of the `MTLPixelFormat`), buffers and heaps by size up to a power of two.
  A group that grows while its mean age rises by 5 minutes a line keeps what it has: nothing in it goes.
- `shared buffers of 16 MB or more: 60 from the game's pool 1010 MB, 4 for textures the CPU reads 64 MB, 0 others 0 MB; 25 with a
  texture over them 400 MB, 30 MB of it in the texture`: those that exist, by the place in the game's code that made them. In a
  build without the addresses of these places it says `and boost doesn't know who makes them in this game build` instead. The game puts a texture over the index buffers of its meshes. The rest of such a buffer is waste, because the
  game gives a small mesh a whole upload page when one is free. A buffer counts with its last texture until the buffer goes, so free
  ones count too, and those that boost holds. One that boost gives back counts without a texture until the game makes the next.
- `the game's buffer pool: free: 0 of 16 MB or more 0 MB, 5 smaller 9 MB, 2 with other options 32 MB; boost holds 6 pages 96 MB; since
  the last line 210 pages given back to the game, 40 buffers 640 MB let go, 3 made of 16 MB or more, 12 smaller; blocks: 41 private (options 0x20) 1312 MB, 1100 MB of
  it used, 7 less than a quarter used, 3 empty 96 MB, at most 5 empty at once; arenas: 2 for uniforms, 1 for arguments`: what Memory trim saw in the last 10
  seconds. Many let go and many made in the same line mean that the trim takes buffers the game still needs. The made ones
  don't include pages that boost gave back, but include a few that never go on the list. Blocks are the buffers of 32 MB or more
  that the game hands out in parts, by their `MTLResourceOptions`. An empty one has no part
  in use, and counts as less than a quarter used too. "At most" is since the last line. If the used and free parts of a block ever
  don't add up to its length, boost logs that once and leaves the blocks out. An arena takes 48 MB for uniforms and 12 MB for arguments. The line is missing when Memory trim is off.
- `memory trim: no frame of the game matched in the first minute, so it does nothing`: boost never saw one of the seven commits, so
  it never looked at the list.
- `a buffer of 75759616 bytes, options 0x0, made at Path of Exile 2+0x35fc8d0 < ...`: a buffer over 64 MB, once for each size, options
  and calls, at most 8 lines.
- `46400 command buffers still there 10 s or more after use, made on thread main (259) at Path of Exile 2+0x3605f44 < Path of
  Exile 2+0x361c4b4 < ...`: the game's command buffers, blit encoders and drawables that stay long
  after they were committed or made, by thread and by the calls that made them, newest call first, as offsets in the file.
  Only for 10 or more from one place, and at most 8 lines. Without an owner in the game, they wait for an autorelease pool
  that never drains. `encoders of boost's own` are those boost made for itself during the sample: a line with them is a leak of boost's.
- `Metal layer (fullscreen): opaque yes, framebufferOnly yes, ...`: the settings of the layer the game presents on. Checked every
  30 seconds, logged once the game is fullscreen and when one changes.

**Late frames.** For each 10 seconds with 5 or more frames over 25 ms, one line at their end:

`14 frames over 25 ms in 10 s: 51.2 fps, worst 48.1 ms at 12:34:07 (GPU busy 20.1, in nextDrawable 0.3); waited for: CPU 9, GPU 4, drawable
1, unknown 0; 0 made pipelines, 5 made textures, 1 read from disk, 2 decompressed memory`

The times in brackets are ms of the worst frame. What a frame waited for follows from its GPU time and its time in `nextDrawable`,
the call that waits for a free image to draw to:

- GPU: the GPU was busy with the game for over 90% of the frame. The game often waits in `nextDrawable` then too, because of the GPU.
- Drawable: not that, and over half of the frame passed in `nextDrawable`, so the wait was for the display.
- Unknown: the GPU still worked on something from before the frame's end half a second after the 10 seconds, or the log ran so late that
  the times were overwritten.
- CPU: all others. The game computed, or waited for something else, such as the disk, memory or another thread.

The last four numbers are frames in which that happened, as in the line for frames over 50 ms. At most 60 of these lines come in a row.
After that there is one for every 30 seconds, and it says how many were left out before it. Each 10 seconds with fewer late frames
give one of the 60 back.

**Splits.** `splits 3 (0.0 per frame), at most 43 render passes in a command buffer` in the health and session lines: how
often a command buffer was split, and the most real render passes in one of the game's command buffers, all its parts
together, after merging and without small passes run as compute.

**Cost.** Frames are counted and timed on every present (one lock, no allocation, and two calls to the kernel for the page counts), about 25 µs a frame.
GPU time and errors need a completion handler on each command buffer, about 0.3 µs each on the game's thread and 0.8 µs on Metal's. No other
thread may ask a command buffer for its times. Together that is about 30 µs on the game's threads for a frame with 10 command buffers, under
0.2% of a frame at 60 fps, measured on an M4 Pro with a frame every 5 ms. The render sizes, the objects that
stay and the time to the screen are only measured for 10 seconds before each health line, about 3% of the time. Nothing is allocated on
the GPU.
The log adds about 5 KB at launch and about 3 KB per 5 minutes, and with many late frames up to 20 KB once and 5 KB more per 5 minutes; past 512 KB it is renamed to `poe2-mac-boost.old.log` at
the next launch and starts over, so the two never take more than about 1 MB.

## What it never touches

- **Game files.** Nothing under the game's folder is written, except the one `resolution_height` number in its config
  when Notch fullscreen size is on (and its undo). Steam's *Verify integrity of game files* never undoes boost.
- **The network.** Boost doesn't use the network or touch game traffic.
- **Gameplay.** Boost doesn't read game state such as characters, items or network data, and doesn't send input. It only
  changes how the game calls Metal and one display-mode function, and shortens one list of free buffers (in memory; nothing on
  disk except the config height above).
- **PoE2 Mac Controller's files and settings.** The only shared thing is the Steam launch option, edited by the rules above.

## Tests

`make test` runs the shared-launch module against fake `localconfig.vdf` files (every cell of the table above, both
install orders), the settings and notch-record readers, the table of game builds, the script that finds the addresses of a new one (on small made-up files), the figures of the health lines, the memory trim on a pool like the game's, a launcher test (the environment it builds for each
combination of installed libraries), a load test with a hardened host that uses the game's bundle id, tests of the
concurrent-compute and pass hooks and kernels on a stand-in host, and the app's command line against a temporary home and
a stand-in Steam folder. Nothing in the tests touches the real Steam or the real game.
