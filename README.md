# 🚧 WORK IN PROGRESS 🚧

> **River Panels is an unfinished, experimental project. It is not ready for use as a daily desktop. Expect bugs, incomplete features, and breaking changes.**

# River Panels

River Panels is a window manager written in Zig for the River Wayland compositor. It arranges existing Linux applications into panels that can be split, tabbed on any edge, floated, pinned, collapsed, and moved between workspaces.

## Why this project exists

The goal is a Linux desktop where an application is a panel, rather than a floating window. The same layout changes made by dragging should also be possible through commands, and undo should restore the previous layout.

Windows and macOS do not let you replace their window managers, while a Linux session does. An earlier browser-based mockup, Ply, could only arrange its own content and could not take over a real application's window. River Panels works with the windows that existing GTK, Qt, Electron, and other applications already provide, so those applications do not need to be rewritten.

River separates the compositor from the window manager. Building on River's `river-window-management-v1` protocol makes it possible to create a custom panel layout without forking and maintaining a whole display server.

## Current state

The repository contains the layout engine, a River session that communicates over Wayland, tab and panel controls, and a standalone HTML demo. Some parts of the documentation below are the original design notes and may describe earlier stages of development.

With Zig 0.17.1 installed:

```sh
zig build test
zig build run -- run examples/desk.panels
zig build demo
```

The last command writes `zig-out/river-panels.html`, which can be opened in a browser to try the panel layout without starting River. To run the actual session with River, build the project and start River with `river -c "river-panels session"`, with the `river-panels` binary on your `PATH`.

---

# Panels instead of windows

Notes from November 2026. This is the River plan, and how it fits on Ubuntu.

## The idea

The goal is a desktop where an app is a panel, not a floating window. Panels can be split, tabbed on any edge, labeled with icons or vertical text, pinned, collapsed, and moved between workspaces. A sentence should be able to make the same edits a drag makes. Pins refuse to close, and undo puts the layout back.

Windows cannot host this. Its window manager is the operating system. macOS is the same kind of wall. A Linux session can, because the program that places windows is replaceable.

## What Ply was

Ply is a website that pretends to be that desk. It places its own notes, terminal, reader, and agenda into panes and tabs. It does not install on a computer, and it cannot take Firefox's window. Pages Ply owns can sit in a frame. A site that refuses to be framed stays blank on purpose. A real session would never put an application inside a browser frame.

## Apps keep the toolkits they already have

GTK, Qt, Electron, and the rest do not need to be rewritten. Each one already hands the display server a surface: a buffer and a size. The program you replace is the one that decides every surface is a floating window with a title bar.

You receive the whole window. Firefox as a panel is one surface. Firefox's own tab strip stays Firefox's. There is no supported way to pull another app's buttons into your widget tree.

## Why River

A Wayland session is two jobs.

- The compositor drives the monitor, the keyboard, the mouse, and the protocol those apps already speak. It also runs XWayland so older programs still show up.
- The window manager decides where each window sits, which one is focused, and what the tab bar looks like.

River 0.4, released 15 March 2026, split those into two programs. River stays the compositor. Your program speaks the `river-window-management-v1` protocol. It proposes a size, hides the windows that are not the selected tab, places the rest, and draws the tab bar as its own decoration. Upstream River keeps the fixes for hardware, scaling, and suspend.

You do not fork River unless the protocol cannot say something you need. The feature that will hit that wall first is a live borrow: one Firefox window drawn in two workspaces at once. The protocol gives each window one position and one size. A hidden tab is already a request. A second live copy is a compositor change.

Sway already has tabbed containers, and Niri can group a column into tabs. Both are someone else's layout. Hyprland moves too fast to fork. Forking any of them means rebasing their display server forever. Writing the window manager against River avoids that.

Small window managers already exist on this protocol. `tinyrwm` is a few hundred lines and can focus, move, and resize. `rijan` is under 600 lines and has been used as a daily tiling setup. The herdr-style chrome is the part those do not include: four edges, vertical labels, pins, undo, and a socket a sentence can drive.

## What you would write

Your window manager, as its own program:

- A tree of panes, tabs, and floating windows.
- Tab bars on the top, bottom, left, or right, with icons, names, or vertical text.
- A rule for a new window: tab in the focused pane, a split, or a float.
- Dialogs float over their parent.
- Shortcuts belong to the session first, so a pin can refuse to close.
- A socket so a sentence or an assistant emits the same edits a drag would, with undo.

River already provides the session underneath: rendering, input, XWayland, and hot-swapping the window manager. If your program crashes, River can still be there and you start it again from the tty.

## How long, with AI, using River

The display server is the multi-year part, and you are not writing it.

For one person who already knows the layout, with AI writing most of the code, and you testing it on a real screen:

- Real apps placed, focused, split, and tabbed on one monitor: about one to two weeks, once River itself is running.
- The herdr-shaped shell: tabs on any edge, workspaces, float, pin, undo, and the sentence socket. About one to two months of focused work.
- A machine you log into every day, with a lock screen, extra monitors, scaling, file dialogs, and screen sharing: several more months of using it and fixing what apps do. That part does not have a clean end.

The first week is setup. River 0.4 is new, and building it wants a recent Zig. If a GTK app and an Electron app are not on screen after that, the rest of the schedule has not started.

Stop and reassess if a hidden tab or a popup is wrong in a way the protocol cannot express. That is the moment a fork becomes the project.

## Developing this from Windows

Write the layout tree and the sentence parser on Windows. Those are ordinary tests and do not need Linux.

WSL can compile the code. It cannot be the desktop. WSL already has its own display bridge onto the Windows desktop. River can run nested inside that, as one window among your Windows windows, and that is only a sketch. It will not own the keyboard or the screen the way a session does.

A virtual machine is optional. VirtualBox is enough for "did this window land in that tab." Skip seamless or enhanced-session modes. Those are a remote desktop, and they hide the thing you are testing. The picture may be software-rendered and slow. That is fine for layout and useless for judging smoothness.

The spare laptop is the real test. Install Linux, leave the desktop unselected or leave it as a second choice, and turn SSH on so you can edit from Windows. A 64-bit machine with Intel graphics from roughly the last fifteen years is the easy case. If the installer lights the screen, it is good enough. Very old NVIDIA cards turn this into a driver project.

## Ubuntu

Yes. Ubuntu can be the base. You do not need a raw Debian install.

Ubuntu already has firmware, networking, sound, and the portals that file dialogs and screen sharing use. That is the tedious part of a raw Debian setup, and Ubuntu has done it.

Ubuntu's normal session is GNOME. River does not take that over from the inside. You install River beside it. At the login screen, the session menu lets you choose River instead of Ubuntu. Logging out brings the menu back, so GNOME stays available. For day-to-day development you can also start River nested inside the Ubuntu desktop. That is the sketch. Choosing River at login is the real session.

Your panel system is the window manager River starts. It is not a GNOME extension, and it is not a theme on top of Ubuntu's windows.

As of 23 November 2026, Ubuntu's official archives do not ship River. River 0.4.0 is the release that split off the window manager. An unofficial PPA has 0.4.x packages aimed at Ubuntu 26.04, and Flathub has `org.riverwm.river`. A login session is simpler with a normal build installed on the system than with Flatpak. Building from source needs Zig, wlroots, and the Wayland libraries. `river-classic` is the older 0.3 compositor, the one that still tiles by itself. That is a different program from this plan.

The spare laptop can run Ubuntu the same way. Install Ubuntu, add River, and keep the Ubuntu session in the login menu until the new one is trustworthy.

## The layout engine

This tree is the layout. Panes, tabs, and floats are data. A dialog is a float whose parent is another window. One pane can hold a tab bar on more than one edge. A label is an icon, a name, or vertical text, and the name can run horizontal or vertical on its own. A new panel tabs into the focused pane, splits that pane, or floats. A pin refuses to close. Collapse, maximize, and moving between workspaces are the same edits. `split` opens an empty sibling and focuses it. That empty pane paints `drop here` in the middle of its content, in the unselected glyph color, and the words go away when a window is in the pane. When an output is unplugged, its windows move to the lowest remaining output, floats stay floating and are clamped to that output, and a share offer of the gone output is cleared. `panel move --pane focused` moves a window into that pane. Undo puts the previous layout back. Dragging the boundary between two panes sets that split's share, the same edit as `split ratio --percent`, and a short click leaves the share. Dragging an outer edge of a parentless float resizes it, the same edit as `panel float` with its geometry flags, and a short click on the edge leaves the size. A float's client is clipped to the content box under its bar, so a larger commit cannot paint past that box, and a tiled window that already matches its pane is left as it is. `theme set` paints the bar, the selected and unselected slots, the glyph on each, and the right-click list, `theme show` prints those colors, and undo restores the previous theme. `theme background --color` fills the output and `theme background --image` draws that picture behind the windows, a missing file leaves the previous background, and undo restores it. `theme background --image` reads a PNG or a PPM, and a file that is neither leaves the previous background. `theme background --image` also reads a baseline JPEG, and a progressive JPEG is refused. The theme and the background path are saved in the config directory and loaded when a session starts, and undo writes the restored theme back. Collapsing a float docks that window as a tab in the pane it left, or in a thin pane along the bottom, and expanding restores the float at its last geometry. A tab click focuses that slot's window even when another tab has the same title, and a dialog whose parent arrives later floats over that parent instead of staying beside it.

The command line is flags, so a person and an assistant emit the same edits. `river-panels run examples/desk.panels` reads that script. `river-panels [--json] [--session <file>] <command>` runs one command, and `--session` replays a saved command log before it. `list` prints one row per panel:

    id workspace pane edge x y w h pinned collapsed floating focused name

`--json` prints the same fields as a JSON array. A name may contain spaces, so it is the last column. `workspace list` prints each workspace, including one with no panels:

    id current panels

`panel next` and `panel previous` move focus through the panels in the current workspace. `workspace next` and `workspace previous` move through workspaces by id, and wrap.

    panel add --name Firefox
    panel add --name Terminal
    tabs place --edge left --name Terminal
    split --direction right
    panel move --pane focused --name Terminal
    panel pin --name Notes
    panel float --name Save --x 100 --y 80 --width 400 --height 280
    panel move --workspace 2 --name Terminal
    workspace use --id 2
    workspace list
    panel next
    workspace next
    list

Zig 0.17.1 builds it.

    zig build test
    zig build run -- run examples/desk.panels

The first line runs the tests. The second prints the desk described in `examples/desk.panels`. Closing the pinned Notes window is refused, and the columns are printed anyway.

## The River adapter

`src/river.zig` is the first `river-window-management-v1` slice. The layout engine stays the source of truth. A test hands the adapter the windows a compositor would report: an output, a window, its title, a parent, a close, a dimensions event, and `manage_start` or `render_start`. The adapter answers with the proposals that protocol already has.

- `propose_dimensions` is the content size, and it is sent only in a manage sequence. A hidden tab still gets that size.
- `set_position` is the content origin, in the output's global coordinates.
- `hide` and `show` follow `Placement.visible`. A tab that is not selected is hidden. A window on another workspace is hidden.
- A window whose parent is known before the first manage sequence is a dialog. The layout engine floats it over the parent, and the adapter asks for `place_above` so it draws above that parent. `panel float` asks for `place_top`, so that window draws above the tiled windows.
- `focus` names the layout's focused window, during manage only.
- Pin is enforced by the layout engine. `requestClose` on a pinned window, or on the parent of a pinned dialog, returns the pin error and the next manage sequence contains no `close` for it.

The fixture is the whole test. It does not open a Wayland socket, start River, or need a display.

A few facts stop at the protocol, and this slice leaves them there:

- One window has one position and one size. A live copy on a second workspace is not proposed.
- The protocol has no pin. The refusal is local, by not sending `close`. A `closed` event means the surface is already gone, so the window leaves the layout.
- `propose_dimensions` of zero means the window chooses its own size. A collapsed tiled window is hidden, and its pane rectangle is not proposed as content.
- Position is write-only. The adapter does not read it back.
- A size the window reports back is not proposed again. If the window reports a different size, the layout size is proposed once more. A second different report is left as the window committed it.
- A parent event after a window is already tiled adopts it as a dialog over that parent, on that parent's output, and a parent of none or an unknown parent leaves the window as it is.
- This slice arranges the first output. A later dimensions event for that output changes the layout size. A window belongs to one workspace and one output; `output list` names every monitor, and `panel move --output` tiles that window on the one you name.
- Shell geometry and the four session keys are `src/chrome.zig`, below. Neither slice opens a display.

## The shell

`src/chrome.zig` is the tab chrome a River session would draw. It reads the layout engine. One `shell` line is a bar, with its edge, rectangle, label mode, and name direction. `tab` lines are the slots inside that bar. `content` is the rectangle the bars leave for the window. A pane can have a bar on more than one edge, including all four. The label mode is `name`, `icon`, or `vertical-text`, and names run `horizontal` or `vertical`.

The bar's x and y are the `set_position` of its `river_shell_surface_v1` node. The width and height are the buffer committed on the render sequence. Tab slots are painted into that buffer. The content rectangle is the window, not another surface.

Alt+Tab and Shift+Alt+Tab are Tab with mod1, and Tab with shift and mod1. They apply `panel next` and `panel previous`. Alt+Down and Alt+Up are Down and Up with mod1. They apply `workspace next` and `workspace previous`. A press cycles. A release of the same key does not. Those four keys are read after the theme from `$XDG_CONFIG_HOME/river-panels/binds`, or `$HOME/.config/river-panels/binds` when that variable is unset, and `bind set` replaces one of them. A lock key stays unbound until `bind set --action lock`, and a press of that key locks the desk the same way as `session lock`.

The shell draws the focused workspace. A window on another workspace is not given a second bar. Each output draws the bars of the windows that belong to it, using that output's size, and an empty output has no bars. An output factor defaults to 1, because river-window-management-v1 does not report a scale, and `output scale --id ID --factor N` lays that output's windows and its 28px bar out in physical pixels divided by N. `session password` stores a salted hash in the owner config directory, `session lock` covers every output, and `session unlock --password` removes that cover only when the hash matches. A collapsed pane's content rectangle is empty, and the window adapter still hides that window instead of proposing a zero size. `session share` offers one whole output for xdg-desktop-portal-wlr to read from the picture River already composites, and `river-panels share-pick` prints that output's name. `session screenshot --output ID --file PATH` runs `grim -o` with that output's name. While the cover is up, typed keys fill a password, Return checks that same hash, and the cover draws the word locked and one dot per character. `session idle --seconds N` locks that desk after N quiet seconds when a password is set, and 0 leaves the timer off. `theme set` saves bar-size, padding, gap, and label-size with the theme, and the bars, the right-click list, and a parentless float use those metrics. `theme set --radius` rounds the tab slots and the right-click rows, and 0 keeps them square. `theme set --border` draws a border inside the tab slots and the right-click rows, and 0 leaves them unbordered. `theme set --hover` colors the unselected slot under the pointer, and the default stays the unselected color. `theme set --font` loads a BDF bitmap for tab titles and right-click rows. `builtin` is the bundled Liberation Sans face on the bar, and label-size still scales that face. A path may also be a TrueType or OpenType file rasterized at label-size. Every panel bar, including a parentless float and a tiled bar, paints the title on the left and three controls on the right: collapse or expand, maximize or restore, and close. A click runs the same command as the list. A pinned window still refuses close. A press on a control does not drag a float. Entering a painted slot sets that arrow even where the client underneath would show a resize cursor, a press that misses the painted slots does not focus, and the bar's input region is those slots so the client does not take the pointer there.

## The session

`river-panels session` is the process River starts. After the theme loads and before the first window is admitted, it reads `$XDG_CONFIG_HOME/river-panels/layout`, or `$HOME/.config/river-panels/layout` when that variable is unset, and puts a later window back by its title. After the layout loads and before the Wayland loop, each line of `$XDG_CONFIG_HOME/river-panels/startup`, or `$HOME/.config/river-panels/startup` when that variable is unset, is started as its own process. River's init runs it, usually `river -c "river-panels session"`. The program reads a `river-window-management-v1` connection, admits the windows, and writes the proposals and the shell geometry this repo already computes. Alt+Tab, Shift+Alt+Tab, Alt+Down, and Alt+Up apply the bindings from the shell.

The connection here is a fixture, one event per line. `examples/session.fixture` is two windows on an 800 by 600 output.

    river-panels session --fixture examples/session.fixture

A line may also be `key <keysym> <modifiers> press`, `close <id>`, or `command` followed by a layout command. A pinned close prints `refused` and the session continues.

When `WAYLAND_DISPLAY` is set and no fixture is given, the same process speaks `river-window-management-v1` on the Wayland socket. It admits each window, writes the proposals and the four keys, and on a render sequence creates one shell surface per tab bar. The bar's node is positioned at the shell rectangle, and the committed buffer is that rectangle, with the tab slots painted into it. A name or vertical-text label draws the title in the slot. A left or right bar draws each title down its slot. A top or bottom bar keeps the name horizontal. An icon label keeps the small mark. `panel icon --image` paints that PNG in a square of label-size, centered in the slot, and `panel icon --image none` returns the small mark. The bar's pointer hit region is the painted tab slots. A press on a slot focuses that window and leaves the slots in order. The cursor there is the default arrow. A release does not focus again. A right-click on a tab bar opens text rows for top, left, bottom, right, name, icon, id, float, and collapse, anchored at the pointer. Choosing an edge places the pressed tab there, the same move as `tabs place --edge --name` for that window, and the other tabs keep their edges. Choosing name, icon, or id sets how that pane's slots are labeled: the window title, the small mark, or the panel id. Choosing float lifts the focused window out of that pane, the same move as `panel float`, and leaves it above the tiled window. A parentless float keeps its own bar on the top of that rectangle, and the client fills the rest. The tiled pane keeps its bar. Dragging that bar moves the float by the pointer's distance. A click only focuses it. Dropping the bar on a tiled bar tabs the window, and the tiled bar stays where it is. Choosing collapse or expand does the same as `panel collapse` or `panel expand` for the focused window in that pane. The row says expand while that pane is collapsed. A collapsed float keeps only its bar. `visit --name` brings that window onto the current workspace and remembers the one it left. `visit end` sends it home and leaves the current workspace where it is. The list shows visit end while that window is visiting. The list shows pin while the focused window in that pane is unpinned, and unpin while it is pinned. Choosing it does the same as `panel pin` or `panel unpin`. The list has close, the same as `panel close`. A pinned window stays, the same refusal as that command. The list shows maximize while that window is not maximized, and restore while it is. Choosing it does the same as `panel maximize` or `panel restore`. The list has undo, one step, the same as `undo`. An empty history stays as it is. The list shows flyout while the focused tab is docked in the pane, and dock while that tab is a flyout. `panel flyout` draws that same window smaller, hanging from its slot, and the other tab fills the pane. `panel dock` puts it back. The slot stays. Float still lifts the window out of the pane. `grant add` files an ask on the one desk-wide list until `grant confirm` or Alt+Return, unless the focused panel already holds manage. `grant show` is that panel's own rows. `grant watch` stays on the socket and sends the new generation. `grant list` is the owner's. `grant panel` opens one panel titled Grants, in its own pane when another window is already open, with one line per row. A click on a row asks to revoke it until the same confirm. Seeing another app needs a row. A capture answers that the row allows it and does not return the other window's picture. Typing into another app is refused, because the protocol has no way to send that input, and the row stays. The list closes on a choice or on a click outside it. Dragging a tab onto another pane's bar tabs the two windows together, the same move as `panel move --pane focused`, and the dropped window takes the slot under the pointer. The selected window fills the content rectangle, and the other tabs in that pane stay hidden on the same rectangle. Dropping on the same bar leaves them tabbed. Dropping in the outer band of the screen splits that window into its own pane on that side. A release in the middle cancels. A tiled window is told to use server-side decoration on every edge, so the seam under the bar and the client do not keep a resize cursor from the bar. It also listens on the unix socket `$XDG_RUNTIME_DIR/river-panels.sock`. Another process applies the same layout commands with `river-panels --live`, for example `river-panels --live split --direction right`. The session sends `manage_dirty`, and the next manage sequence proposes the new layout. `--fixture` still reads the line connection, including when a display name is set, and still prints the shell geometry. A live copy of one window and a zero-size collapsed window stay where the earlier slices left them.

Copy `share/wayland-sessions/river-panels.desktop` into `/usr/share/wayland-sessions` to list River Panels for every account on the machine. Copy the same file into `$XDG_DATA_HOME/wayland-sessions`, or into `~/.local/share/wayland-sessions` when that variable is unset, to list it for one user without root.

This machine has no `river` package and no `river` binary, so a nested River was not started.

## Try the panels

`zig build demo` writes `zig-out/river-panels.html`. Open that file. The page draws the panel chrome and asks this layout engine for every rectangle. It does not start River, and it does not listen on a port.

Zig 0.17.1 is at <https://ziglang.org/download/>.

On Windows, in this folder:

    zig build demo
    start zig-out\river-panels.html

On Linux:

    zig build demo
    xdg-open zig-out/river-panels.html

Double-clicking the file does the same thing. The buttons are new panel, split, the four tab edges, name or icon or vertical text, pin, collapse, maximize, and undo. Each button sends the same command the CLI accepts. A pinned panel will not close. Placing the focused tab on another edge leaves the other tabs where they are, so one pane can show more than one bar. Alt+Tab focuses the next panel, and Shift+Alt+Tab focuses the previous one. Alt+Down focuses the next workspace, and Alt+Up focuses the previous one.
