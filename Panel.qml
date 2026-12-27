import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

/*
 * Oshelly: run one of your shell commands from the bar.
 *
 * The panel does not read the configs. It asks oshelly for the list with
 * `list --json`, and clicking a name asks oshelly to launch it with `run`.
 * That keeps one parser and one idea of what a name means, and it means this
 * file has no opinion about terminals or about the config syntax. The CLI
 * marks each command as local (oshelly.conf) or shared (oshelly.shared.conf), and
 * the panel draws them as two sections with their own edit pencil. A command
 * named "Group / Label" is drawn in a collapsible Group section under its
 * Local or Shared section, with Label on the row. Names without a valid group
 * prefix go into General, the first group in each section. Right-clicking a
 * command pins it in a Pinned section at the top; right-clicking again unpins it.
 *
 * The CLI starts the terminal and returns. It does not run the command
 * itself, and this panel does not either, so an interactive script is just
 * another line in the config.
 */
Panel {
    id: root

    moduleName: "h1st0ry3d.oshelly"
    ipcTarget: "h1st0ry3d.oshelly"
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight

    // -- the program this panel needs
    /*
     * Where oshelly is looked for, in order. The first is the conventional
     * place for something installed system-wide; the second needs no
     * privileges, which is why it is here too.
     */
    readonly property string homeDir: Quickshell.env("HOME") || ""
    readonly property string settingsPath: root.homeDir + "/.config/oshelly/settings.json"

    readonly property var cliCandidates: [
        "/usr/local/bin/oshelly",
        root.homeDir + "/.local/bin/oshelly"
    ]

    // Resolved once at startup. Empty until the probe finishes, so nothing is
    // sent at a path that has not been checked.
    property string cliPath: ""
    property bool cliMissing: false

    /*
     * The CLI launches a terminal, and a terminal needs the session it is in:
     * WAYLAND_DISPLAY, DISPLAY, XDG_RUNTIME_DIR, DBUS_SESSION_BUS_ADDRESS and
     * the rest. Unlike the odisplay panel, this Process therefore inherits
     * the shell's environment instead of clearing it. The command that runs in
     * the terminal is the user's own code and already has the user's access;
     * withholding the environment would only stop the terminal from opening.
     */

    /*
     * Find oshelly, and say so plainly if it is not there. A panel whose
     * buttons silently do nothing is the outcome to avoid, so this is checked at
     * startup rather than discovered on the first click.
     */
    Process {
        id: cliProbe
        running: false
        property int attempt: 0
        stdout: SplitParser { onRead: function(chunk) {} }
        stderr: SplitParser { onRead: function(chunk) {} }
        command: ["/usr/bin/test", "-x", root.cliCandidates[cliProbe.attempt]]

        onExited: function(code) {
            if (code === 0) {
                root.cliPath = root.cliCandidates[cliProbe.attempt]
                root.cliMissing = false
                // A previous probe may have left "not installed" on screen.
                // Clear it now rather than leaving it there until the list
                // below finishes reading.
                root.statusIsError = false
                root.statusText = "Run a command"
                root.statusDetail = ""
                // The panel may have been opened while this probe was still
                // running, and refresh does nothing without a path. Read now
                // as well, so which of the two happened first does not decide
                // whether the panel has any rows.
                root.refresh()
                return
            }
            cliProbe.attempt++
            if (cliProbe.attempt < root.cliCandidates.length) {
                cliProbe.command = ["/usr/bin/test", "-x", root.cliCandidates[cliProbe.attempt]]
                cliProbe.running = true
                return
            }
            root.cliMissing = true
            root.statusIsError = true
            root.statusText = "oshelly is not installed."
            root.statusDetail = "Put the oshelly binary at " + root.cliCandidates[0]
                + " or " + root.cliCandidates[1] + ", then reopen the panel."
        }
    }

    // A probe is not repeated on its own. Opening the panel tries again, which
    // is what makes "build the CLI and reopen the panel" work without
    // restarting the shell. A successful probe leaves cliMissing false, so
    // later opens read the config instead of testing for the binary again.
    function probe() {
        if (cliProbe.running) return
        cliProbe.attempt = 0
        cliProbe.command = ["/usr/bin/test", "-x", root.cliCandidates[0]]
        cliProbe.running = true
    }

    // -- the list, read back from oshelly
    /*
     * The commands exactly as the CLI parsed them. The panel does not keep a
     * second copy of the file, because then a line with a typo in it could be
     * drawn one way here and refused another way there.
     */
    property var loaded: null
    property bool loadedReady: false
    property bool configError: false
    readonly property var allCommands: root.loadedReady && root.loaded && root.loaded.commands
        ? root.loaded.commands : []

    // The CLI marks each command with the file it came from. Keeping the two
    // lists apart lets the panel draw the Local and Shared sections while the
    // flat `commands` list still drives the keyboard cursor across both.
    readonly property var localCommands: {
        var out = []
        for (var index = 0; index < root.allCommands.length; index++) {
            var entry = root.allCommands[index]
            if (entry && entry.section !== "shared") out.push(entry)
        }
        return out
    }
    readonly property var sharedCommands: {
        var out = []
        for (var index = 0; index < root.allCommands.length; index++) {
            var entry = root.allCommands[index]
            if (entry && entry.section === "shared") out.push(entry)
        }
        return out
    }
    readonly property var commands: {
        var out = []
        for (var index = 0; index < root.localCommands.length; index++) out.push(root.localCommands[index])
        for (var sharedIndex = 0; sharedIndex < root.sharedCommands.length; sharedIndex++)
            out.push(root.sharedCommands[sharedIndex])
        return out
    }
    // Pinned is a second view of the same commands, not another config list.
    // The CLI has already removed names that no longer match either file.
    // The CLI lists commands in config order and does not say when each was
    // pinned, so the panel keeps the pin order itself from settings.json: the
    // first pinned name is the oldest pin. Pinned entries are drawn oldest
    // pinned first.
    property var pinnedOrder: []

    readonly property var pinnedCommands: {
        var out = []
        for (var index = 0; index < root.allCommands.length; index++) {
            var entry = root.allCommands[index]
            if (entry && entry.pinned === true) out.push(entry)
        }
        // Date added, oldest pinned first: settings.json remembers the order
        // commands were pinned in. Keep that order; anything pinned but missing
        // from it (should not happen) stays at the end in config order.
        var order = root.pinnedOrder
        if (order && order.length > 0) {
            out.sort(function(a, b) {
                var ai = order.indexOf(String(a.name))
                var bi = order.indexOf(String(b.name))
                if (ai < 0) ai = order.length
                if (bi < 0) bi = order.length
                return ai - bi
            })
        }
        return out
    }

    // -- collapsible groups
    /*
     * A command name written as "Strata / Start Engine" belongs to the group
     * "Strata" and draws as "Start Engine" inside it. The CLI splits the name
     * and sends group and label, so the panel uses the same rule everywhere.
     * The fallback keeps a group working with an older CLI that sent only the
     * full name. Commands without a prefix use General, and each Local/Shared
     * section gets its own General block.
     */
    property var collapsedGroups: ({})

    function splitName(name) {
        var text = String(name === undefined || name === null ? "" : name).trim()
        var at = text.indexOf("/")
        if (at < 0) return { group: "General", label: text }
        var group = text.slice(0, at).trim()
        var label = text.slice(at + 1).trim()
        if (group === "" || label === "") return { group: "General", label: text }
        return { group: group, label: label }
    }

    function entryGroup(entry) {
        if (entry && entry.group !== undefined && entry.group !== null
                && String(entry.group) !== "")
            return String(entry.group)
        return root.splitName(entry ? entry.name : "").group
    }

    function entryLabel(entry) {
        if (entry && entry.label !== undefined && entry.label !== null
                && String(entry.label) !== "")
            return String(entry.label)
        return root.splitName(entry ? entry.name : "").label
    }

    function groupKey(section, group) {
        return String(section) + "\u0000" + String(group)
    }

    function sectionRows(section, entries, collapsed) {
        var blocks = []
        for (var index = 0; index < entries.length; index++) {
            var entry = entries[index]
            var group = root.entryGroup(entry)
            if (group === "") group = "General"
            var block = null
            for (var blockIndex = 0; blockIndex < blocks.length; blockIndex++) {
                if (blocks[blockIndex].name === group) {
                    block = blocks[blockIndex]
                    break
                }
            }
            if (block === null) {
                block = {
                    kind: "group",
                    key: root.groupKey(section, group),
                    name: group,
                    commands: []
                }
                blocks.push(block)
            }
            block.commands.push(entry)
        }

        // General is a fallback group, not merely the first group encountered
        // in the file. Put it before every explicitly named group, while
        // preserving the order of the named groups themselves.
        var orderedBlocks = []
        for (var generalIndex = 0; generalIndex < blocks.length; generalIndex++) {
            if (blocks[generalIndex].name === "General")
                orderedBlocks.push(blocks[generalIndex])
        }
        for (var otherIndex = 0; otherIndex < blocks.length; otherIndex++) {
            if (blocks[otherIndex].name !== "General")
                orderedBlocks.push(blocks[otherIndex])
        }

        var rows = []
        for (var rowIndex = 0; rowIndex < orderedBlocks.length; rowIndex++) {
            var item = orderedBlocks[rowIndex]
            var folded = collapsed && collapsed[item.key] === true
            rows.push({
                kind: "group",
                key: item.key,
                name: item.name,
                count: item.commands.length,
                collapsed: folded
            })
            if (folded) continue
            for (var commandIndex = 0; commandIndex < item.commands.length; commandIndex++) {
                rows.push({
                    kind: "command",
                    key: "command-" + section + "-" + String(item.commands[commandIndex].name),
                    entry: item.commands[commandIndex],
                    indented: true,
                    group: item.name,
                    section: section
                })
            }
        }
        return rows
    }

    readonly property var localRows: {
        var collapsed = root.collapsedGroups
        return root.sectionRows("local", root.localCommands, collapsed)
    }
    readonly property var sharedRows: {
        var collapsed = root.collapsedGroups
        return root.sectionRows("shared", root.sharedCommands, collapsed)
    }
    readonly property var pinnedRows: {
        var rows = []
        for (var index = 0; index < root.pinnedCommands.length; index++) {
            rows.push({
                kind: "command",
                key: "pinned-" + String(root.pinnedCommands[index].name),
                entry: root.pinnedCommands[index],
                indented: false,
                // Unlike the original group row, Pinned shows the full name
                // so commands with the same short label stay distinguishable.
                showFullName: true
            })
        }
        return rows
    }

    // The arrow keys walk only what is on screen, so a collapsed group is
    // skipped until its header is opened. Group headers are in the walk order
    // too: left collapses the group a command belongs to, right expands a
    // collapsed group the cursor is on. Keep the row objects rather than just
    // names: a pinned command also occurs in its original Local/Shared group.
    readonly property var visibleRows: {
        var rows = root.pinnedRows.concat(root.localRows).concat(root.sharedRows)
        var out = []
        for (var index = 0; index < rows.length; index++) {
            if (rows[index].kind === "command" || rows[index].kind === "group") out.push(rows[index])
        }
        return out
    }

    onVisibleRowsChanged: {
        if (root.cursor >= root.visibleRows.length)
            root.cursor = Math.max(0, root.visibleRows.length - 1)
    }

    function toggleGroup(key) {
        var next = {}
        for (var existing in root.collapsedGroups)
            next[existing] = root.collapsedGroups[existing]
        next[key] = !next[key]
        root.collapsedGroups = next
    }

    // Left arrow: collapse the group the cursor is on. If the cursor is on a
    // command inside a group, collapse that group and select its header row.
    // If the cursor is on an expanded group header, collapse it (cursor stays).
    // Pinned commands (no group) are left alone.
    function collapseGroupUnderCursor() {
        if (root.cursor < 0 || root.cursor >= root.visibleRows.length) return
        var row = root.visibleRows[root.cursor]
        if (row.kind === "command" && row.group !== undefined && row.group !== null) {
            var targetKey = root.groupKey(row.section, row.group)
            root.toggleGroup(targetKey)
            // Select the group header after collapsing its commands out of view.
            for (var i = 0; i < root.visibleRows.length; i++) {
                if (root.visibleRows[i].kind === "group" && root.visibleRows[i].key === targetKey) {
                    root.cursor = i
                    return
                }
            }
        } else if (row.kind === "group" && row.collapsed !== true) {
            root.toggleGroup(row.key)
        }
    }

    // Right arrow: expand a collapsed group the cursor is on. Everything else
    // is left alone.
    function expandGroupUnderCursor() {
        if (root.cursor < 0 || root.cursor >= root.visibleRows.length) return
        var row = root.visibleRows[root.cursor]
        if (row.kind === "group" && row.collapsed === true) {
            root.toggleGroup(row.key)
        }
    }

    readonly property string configPath: root.loaded && root.loaded.path
        ? root.loaded.path : "~/.config/oshelly/oshelly.conf"
    readonly property string sharedConfigPath: root.loaded && root.loaded.sharedPath
        ? root.loaded.sharedPath : "~/.config/oshelly/oshelly.shared.conf"

    // -- status
    property bool statusIsError: false
    property string statusText: "Run a command"
    property string statusDetail: ""

    // The row the keyboard is on. A click is the ordinary way to use this, but
    // a bar panel is reachable by keyboard, and a list that cannot be walked
    // with the arrow keys is a list that only works with a mouse.
    property int cursor: 0

    // Index into pinnedCommands to launch right after a global summon, or -1
    // when none is pending. Set by open() from omarchy-shell keybindings.
    property int pendingLaunchPinned: -1

    // Commands finished loading; if a global summon asked to launch a pinned
    // entry but the list wasn't ready yet, do it now.
    onLoadedReadyChanged: {
        if (root.opened && root.pendingLaunchPinned >= 0) {
            root.doPendingLaunch()
        }
    }

    /*
     * An oversized reply is cut off rather than collected whole. The CLI
     * prints a list of names, so this is a backstop, not a budget to fill.
     */
    readonly property int outputLimit: 65536

    /*
     * oshelly launches a terminal and exits. This is only a backstop for one
     * that has wedged, and it is generous because a machine under load can be
     * slow to start a terminal.
     */
    readonly property int actionWatchdogMs: 15000
    readonly property int settingsWatchdogMs: 5000

    // The power column on each command row. One glyph, so it is narrower than
    // the command button.
    readonly property int closeColumnWidth: Style.space(32)
    readonly property int columnGap: Style.space(6)

    function refresh() {
        if (root.cliPath === "") return
        if (settingsProcess.running) {
            // A read already in flight finishes rather than being restarted.
            // Starting a second one would throw away the JSON being read.
            root.settingsAgain = true
        } else {
            settingsProcess.buffer = ""
            settingsProcess.failure = ""
            settingsProcess.command = [root.cliPath, "list", "--json"]
            settingsProcess.running = true
            settingsTimeout.restart()
        }
        // Read the pinned order too, independent of the command list, so Pinned
        // shows oldest pinned first even while the command list is loading.
        if (!pinnedOrderProcess.running) {
            pinnedOrderProcess.buffer = ""
            pinnedOrderProcess.failure = ""
            pinnedOrderProcess.running = true
        }
    }

    // Called by the shell when the panel is summoned globally, e.g.
    //   omarchy-shell shell toggle h1st0ry3d.oshelly '{"launchPinned":0}'
    // Stores which pinned entry to launch once the panel is open, then shows
    // the panel (overriding Panel.open which normally just calls show()).
    function open(payloadJson) {
        var payload = {}
        if (payloadJson) {
            try { payload = JSON.parse(String(payloadJson)) } catch (e) {}
        }
        if (typeof payload.launchPinned === "number") {
            pendingLaunchPinned = payload.launchPinned
        }
        // Show the panel: Panel.open() normally just calls panelController.show().
        root.controller.show()
        // If already open and commands loaded, launch now. Otherwise
        // onOpenedChanged / onLoadedReadyChanged will pick it up.
        if (root.opened && root.loadedReady && pendingLaunchPinned >= 0) {
            root.doPendingLaunch()
        }
    }

    // Launch the pending pinned entry. Called when the panel is open and the
    // command list has loaded. Only clears pendingLaunchPinned after a launch
    // actually happens, so a retry on loadedReadyChanged still works if the
    // list wasn't ready yet.
    function doPendingLaunch() {
        if (root.pendingLaunchPinned < 0) return
        var idx = root.pendingLaunchPinned
        var pinned = root.pinnedCommands
        if (idx >= 0 && idx < pinned.length) {
            root.pendingLaunchPinned = -1
            root.launch(pinned[idx].name)
        }
    }

    property bool settingsAgain: false

    Process {
        id: settingsProcess
        running: false
        property string buffer: ""
        property string failure: ""

        // An empty split marker hands over raw chunks, so an oversized reply
        // can be cut off. A line-buffered parser has to hold the whole line.
        stdout: SplitParser {
            splitMarker: ""
            onRead: function(chunk) {
                if (settingsProcess.buffer.length <= root.outputLimit)
                    settingsProcess.buffer += chunk
            }
        }
        stderr: SplitParser {
            onRead: function(line) { settingsProcess.failure = line }
        }
        command: [root.cliPath, "list", "--json"]

        onExited: function(code) {
            settingsTimeout.stop()
            var text = settingsProcess.buffer
            settingsProcess.buffer = ""

            // Whatever happened, a read that was asked for while this one was
            // running still has to happen.
            if (root.settingsAgain) {
                root.settingsAgain = false
                root.refresh()
                return
            }
            if (code !== 0) {
                root.configError = true
                root.loadedReady = false
                root.statusIsError = true
                root.statusText = "Could not read the oshelly config."
                root.statusDetail = root.sentence(
                    settingsProcess.failure !== "" ? settingsProcess.failure : text)
                return
            }

            var parsed = null
            try { parsed = JSON.parse(String(text).trim() || "null") } catch (e) { parsed = null }
            if (!parsed || !parsed.commands) {
                root.configError = true
                root.loadedReady = false
                root.statusIsError = true
                root.statusText = "Could not read the oshelly settings."
                root.statusDetail = "oshelly printed something this panel does not understand."
                return
            }

            root.loaded = parsed
            root.loadedReady = true
            root.configError = false
            if (!root.cliMissing) {
                root.statusIsError = false
                root.statusDetail = ""
                root.statusText = "Run a command"
            }
            if (root.cursor >= root.visibleRows.length)
                root.cursor = Math.max(0, root.visibleRows.length - 1)
        }
    }

    // -- pinned order: oldest pinned first
    /*
     * settings.json remembers the order commands were pinned in. The panel
     * reads it here so Pinned shows oldest pinned first instead of config
     * order. This is independent of the command list, so the two reads can
     * be in flight at the same time.
     */
    Process {
        id: pinnedOrderProcess
        running: false
        property string buffer: ""
        property string failure: ""

        stdout: SplitParser {
            splitMarker: ""
            onRead: function(chunk) {
                if (pinnedOrderProcess.buffer.length <= root.outputLimit)
                    pinnedOrderProcess.buffer += chunk
            }
        }
        stderr: SplitParser {
            onRead: function(line) { pinnedOrderProcess.failure = line }
        }
        command: ["/usr/bin/cat", root.settingsPath]

        onExited: function(code) {
            var text = pinnedOrderProcess.buffer
            pinnedOrderProcess.buffer = ""
            var order = null
            if (code === 0) {
                try { order = JSON.parse(String(text).trim() || "null") } catch (e) { order = null }
            }
            if (!order || !Array.isArray(order.pinned)) {
                root.pinnedOrder = []
                return
            }
            root.pinnedOrder = order.pinned
        }
    }

    Timer {
        id: settingsTimeout
        interval: root.settingsWatchdogMs
        repeat: false
        onTriggered: {
            if (!settingsProcess.running) return
            settingsProcess.failure = "oshelly did not answer in time."
            settingsProcess.signal(15)
        }
    }

    // -- one action at a time
    /*
     * `run` and `edit` are both one short call to oshelly that hands work to
     * another program and returns. Sharing the process keeps the panel from
     * needing two copies of the watchdog, the error line and the close-on-
     * success rule.
     */
    property string pendingAction: ""
    property string pendingName: ""
    property string pendingValue: ""
    property string pendingSection: "local"
    property bool actionTimedOut: false

    function beginAction(kind, name, status, command) {
        root.pendingAction = kind
        root.pendingName = name
        root.actionTimedOut = false
        root.statusIsError = false
        root.statusDetail = ""
        root.statusText = status
        actionProcess.output = ""
        actionProcess.failure = ""
        actionProcess.command = command
        actionProcess.running = true
        actionTimeout.restart()
    }

    function launch(name) {
        if (root.cliPath === "" || actionProcess.running) return
        root.beginAction("run", String(name), "Launching " + root.plain(name, 60),
            [root.cliPath, "run", String(name)])
    }

    /*
     * A command can run with no terminal at all: the CLI starts an AppImage
     * on its own because the application draws its own window. Such a row says
     * so with a window glyph and a disabled button, since there is nothing for
     * a power button to close.
     */
    function detached(entry) {
        return entry !== undefined && entry !== null && entry.detached === true
    }

    function applyCloseLocally(name, close) {
        if (!root.loaded || !root.loaded.commands) return
        var next = JSON.parse(JSON.stringify(root.loaded))
        for (var index = 0; index < next.commands.length; index++) {
            if (next.commands[index].name === name) next.commands[index].close = close
        }
        root.loaded = next
    }

    /*
     * The power button on a row. It is a setting, not a launch, so it writes
     * through the CLI and leaves the panel open. The local row changes first
     * so the button answers the click; a failed write puts it back.
     */
    function toggleClose(entry) {
        if (root.cliPath === "" || actionProcess.running) return
        var on = entry.close !== true
        root.pendingValue = on ? "on" : "off"
        root.applyCloseLocally(entry.name, on)
        root.beginAction("close", entry.name,
            on ? "Closing the terminal after this command" : "Keeping the terminal open",
            [root.cliPath, "set", "close", entry.name, on ? "on" : "off"])
    }

    function applyPinLocally(name, pinned) {
        if (!root.loaded || !root.loaded.commands) return
        var next = JSON.parse(JSON.stringify(root.loaded))
        for (var index = 0; index < next.commands.length; index++) {
            if (next.commands[index].name === name) next.commands[index].pinned = pinned
        }
        root.loaded = next
    }

    // Right-click is the pin toggle. The optimistic update makes the first pin
    // appear immediately; a failed write restores the previous state below.
    function togglePin(entry) {
        if (root.cliPath === "" || actionProcess.running) return
        var on = entry.pinned !== true
        root.pendingValue = on ? "on" : "off"
        root.applyPinLocally(entry.name, on)
        root.beginAction("pin", entry.name,
            on ? "Pinning " + root.plain(entry.name, 60) : "Unpinning " + root.plain(entry.name, 60),
            [root.cliPath, "set", "pinned", entry.name, on ? "on" : "off"])
    }

    /*
     * The pencil on each section header, and the same division of work as
     * `run`: the CLI knows where that section's config is and how to ask the
     * desktop for its editor, so a panel in the bar and a menu bar app cannot
     * disagree about which file opens or which editor opens it.
     */
    function editConfig(section) {
        if (root.cliPath === "" || actionProcess.running) return
        var which = section === "shared" ? "shared" : "local"
        root.pendingSection = which
        root.beginAction("edit", "", "Opening the " + which + " config...",
            [root.cliPath, "edit", which])
    }

    Process {
        id: actionProcess
        running: false
        property string output: ""
        property string failure: ""

        stdout: SplitParser {
            onRead: function(line) { actionProcess.output = line }
        }
        stderr: SplitParser {
            onRead: function(line) { actionProcess.failure = line }
        }
        command: [root.cliPath, "run", ""]

        onExited: function(code) {
            actionTimeout.stop()
            if (root.actionTimedOut) {
                root.actionTimedOut = false
                root.statusIsError = true
                if (root.pendingAction === "pin") {
                    root.applyPinLocally(root.pendingName, root.pendingValue !== "on")
                    root.statusText = "Could not change Pinned"
                    root.statusDetail = "The setting was not saved. Run `oshelly doctor` in a terminal."
                } else if (root.pendingAction === "close") {
                    root.applyCloseLocally(root.pendingName, root.pendingValue !== "on")
                    root.statusText = "Could not change Close after run"
                    root.statusDetail = "The setting was not saved. Run `oshelly doctor` in a terminal."
                } else {
                    root.statusText = "oshelly did not answer."
                    root.statusDetail = root.pendingAction === "edit"
                        ? "The " + root.pendingSection + " config was not opened. Run `oshelly doctor` in a terminal."
                        : "The command was not launched. Run `oshelly doctor` in a terminal."
                }
                return
            }
            if (code === 0) {
                root.statusIsError = false
                if (root.pendingAction === "pin") {
                    root.statusText = (root.pendingValue === "on" ? "Pinned " : "Unpinned ")
                        + root.plain(root.pendingName, 40)
                    // Unlike run and edit, pinning leaves the panel open so the
                    // new top section can be used immediately.
                    return
                }
                if (root.pendingAction === "close") {
                    root.statusText = (root.pendingValue === "on"
                        ? "Close after run: on for "
                        : "Close after run: off for ") + root.plain(root.pendingName, 40)
                    return
                }
                if (root.pendingAction === "edit") {
                    root.statusText = "Editing the " + root.pendingSection + " config"
                } else {
                    root.statusText = "Launched " + root.plain(root.pendingName, 60)
                }
                // The terminal or the editor is already opening. Leaving the
                // panel on top of it would hide the thing the click was for.
                root.close()
                return
            }
            root.statusIsError = true
            if (root.pendingAction === "pin") {
                root.applyPinLocally(root.pendingName, root.pendingValue !== "on")
                root.statusText = "Could not change Pinned"
            } else if (root.pendingAction === "close") {
                root.applyCloseLocally(root.pendingName, root.pendingValue !== "on")
                root.statusText = "Could not change Close after run"
            } else if (root.pendingAction === "edit") {
                root.statusText = "Could not open the " + root.pendingSection + " config"
            } else {
                root.statusText = "Could not run " + root.plain(root.pendingName, 60)
            }
            root.statusDetail = root.sentence(
                actionProcess.failure !== "" ? actionProcess.failure : actionProcess.output)
        }
    }

    Timer {
        id: actionTimeout
        interval: root.actionWatchdogMs
        repeat: false
        onTriggered: {
            if (!actionProcess.running) return
            root.actionTimedOut = true
            actionProcess.signal(15)
        }
    }

    // -- one row: a command, or a collapsible group header
    Component {
        id: sectionRowDelegate
        Item {
            id: rowRoot
            required property var modelData
            readonly property bool isGroup: rowRoot.modelData.kind === "group"
            readonly property var entry: rowRoot.isGroup
                ? ({ name: "", command: "", close: false, detached: false, pinned: false })
                : rowRoot.modelData.entry

            width: parent.width
            height: rowRoot.isGroup ? Style.space(30) : Style.space(34)

            Item {
                id: commandContent
                visible: !rowRoot.isGroup
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: rowRoot.modelData.indented === true ? Style.space(12) : 0
                anchors.top: parent.top
                anchors.bottom: parent.bottom

                Button {
                    id: commandButton
                    anchors.left: parent.left
                    anchors.right: closeButton.left
                    anchors.rightMargin: root.columnGap
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    bordered: true
                    enabled: !actionProcess.running
                    // A click is the ordinary use; the cursor is what makes the
                    // same row reachable by arrow keys once the panel has focus.
                    selected: root.isCursorOn(rowRoot.modelData)
                    text: rowRoot.modelData.showFullName === true
                        ? String(rowRoot.entry.name)
                        : root.entryLabel(rowRoot.entry)
                    tooltipText: root.commandHint(rowRoot.entry.command)
                    onClicked: root.launch(rowRoot.entry.name)
                    onRightClicked: root.togglePin(rowRoot.entry)
                }

                /*
                 * The power button is the per-command close setting. Selected
                 * means the terminal closes after this command; unselected
                 * means it stays open. It is a setting, so it writes through
                 * the CLI and does not launch anything.
                 *
                 * A row that runs without a terminal swaps the glyph for a
                 * window and disables the button, because there is no setting
                 * left for a click to change. U+F2D0 is fa-window-maximize, in
                 * the same Nerd Font range as the power glyph.
                 */
                Button {
                    id: closeButton
                    readonly property bool detached: root.detached(rowRoot.entry)
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: root.closeColumnWidth
                    bordered: true
                    enabled: !actionProcess.running && !detached
                    selected: rowRoot.entry.close === true
                    active: selected
                    text: closeButton.detached ? "\uf2d0" : "\uf011"
                    tooltipText: closeButton.detached
                        ? "AppImage: runs on its own, with no terminal"
                        : rowRoot.entry.close === true
                            ? "Terminal closes after this command"
                            : "Terminal stays open after this command"
                    onClicked: root.toggleClose(rowRoot.entry)
                }
            }

            Button {
                id: groupButton
                visible: rowRoot.isGroup
                anchors.fill: parent
                // Show a border around a selected group header so the cursor
                // position is visible on collapsed groups too.
                bordered: rowRoot.isGroup && root.isCursorOn(rowRoot.modelData)
                leftAlign: true
                fontSize: Style.font.bodySmall
                // U+F054 is fa-chevron-right, U+F078 is fa-chevron-down.
                iconText: !rowRoot.isGroup ? ""
                    : (rowRoot.modelData.collapsed === true ? "\uf054" : "\uf078")
                text: rowRoot.isGroup ? String(rowRoot.modelData.name) : ""
                tooltipText: !rowRoot.isGroup ? ""
                    : (rowRoot.modelData.collapsed === true ? "Expand " : "Collapse ")
                        + root.plain(rowRoot.modelData.name, 40)
                        + " (" + rowRoot.modelData.count
                        + (rowRoot.modelData.count === 1 ? " command)" : " commands)")
                onClicked: {
                    if (rowRoot.isGroup) root.toggleGroup(rowRoot.modelData.key)
                }
            }
        }
    }

    // -- keyboard
    function moveCursor(dy) {
        if (root.visibleRows.length === 0) return
        root.cursor = (root.cursor + dy + root.visibleRows.length) % root.visibleRows.length
    }

    function isCursorOn(row) {
        if (root.cursor < 0 || root.cursor >= root.visibleRows.length) return false
        return root.visibleRows[root.cursor].key === row.key
    }

    function activateCursor() {
        if (root.visibleRows.length === 0) return
        if (root.cursor < 0 || root.cursor >= root.visibleRows.length) return
        var row = root.visibleRows[root.cursor]
        if (row.kind === "group") {
            root.toggleGroup(row.key)
        } else {
            root.launch(row.entry.name)
        }
    }

    // -- untrusted text
    /*
     * Names and the CLI's own error lines come off disk or out of a program,
     * and some of the labels here are rendered by the shell itself, where
     * textFormat cannot be set. Strip what a rich-text renderer could act on
     * and cap the length, for those labels.
     *
     * A line break becomes a space rather than being dropped, so a wrapped
     * label reads as one line rather than two glued-together words.
     */
    function plain(value, limit) {
        var source = String(value === undefined || value === null ? "" : value)
        var cleaned = ""
        for (var index = 0; index < source.length && cleaned.length < limit; index++) {
            var character = source[index]
            var code = source.charCodeAt(index)
            var notSurrogate = !(code >= 0xd800 && code <= 0xdfff)
            var printable = code >= 0x20 && code !== 0x7f && code < 0xa0
            if (notSurrogate && (character === " " || character === "\n" || character === "\r" || character === "\t")) {
                if (cleaned === "" || /\s$/.test(cleaned)) continue
                cleaned += " "
            } else if (printable && notSurrogate && character !== "<" && character !== ">" && character !== "&") {
                cleaned += character
            }
        }
        return cleaned.trim()
    }

    /*
     * The CLI's error lines are already one sentence, and the Text that shows
     * them is Text.PlainText, so this only joins and trims. It deliberately
     * keeps <, > and &: an error may quote a command containing && or a
     * redirect, and dropping those characters would change what it says.
     */
    /*
     * The tooltip is the command itself, shortened so a long pipeline does
     * not make a tooltip wider than the panel. The name is what the row says;
     * this is the "what will run" a person wants before clicking.
     */
    function commandHint(command) {
        var text = String(command === undefined || command === null ? "" : command).trim()
        if (text === "") return "Run this in your default terminal"
        if (text.length > 64) text = text.slice(0, 63) + "…"
        return text
    }

    function sentence(value) {
        var lines = String(value === undefined || value === null ? "" : value).split(/\r?\n/)
        var parts = []
        for (var index = 0; index < lines.length; index++) {
            var line = lines[index].trim()
            if (line !== "") parts.push(line)
        }
        if (parts.length === 0) return ""
        var text = parts.join(" ")
        return /[.!?]$/.test(text) ? text : text + "."
    }

    function clearStatus() {
        if (root.cliMissing) return
        if (root.configError) return
        root.statusIsError = false
        root.statusDetail = ""
        root.statusText = "Run a command"
    }

    /*
     * Opening re-reads the file, so an edit made in a terminal shows up on the
     * next open rather than needing a shell restart. Closing clears the result
     * line: a failure is worth seeing until the panel is dismissed, and the
     * panel is dismissed to get it out of the way.
     */
    onOpenedChanged: {
        if (root.opened) {
            root.cursor = 0
            root.clearStatus()
            if (root.cliMissing) root.probe()
            else root.refresh()
            // A global summon may ask to launch a pinned entry right away.
            root.doPendingLaunch()
            return
        }
        root.clearStatus()
    }

    Component.onCompleted: root.probe()

    // -- the bar icon
    BarIconButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        // U+F120 is fa-terminal in the bar font (JetBrainsMono Nerd Font).
        // Written as an escape: the glyph is in the private use area and does
        // not survive being pasted into a source file as a literal character.
        text: "\uf120"
        tooltipText: "Oshelly: run a shell command"
        onPressed: function(button) {
            root.toggle()
        }
    }

    // -- the panel
    KeyboardPanel {
        id: dropdown
        anchorItem: button
        owner: root
        bar: root.bar
        open: root.opened
        focusTarget: keyCatcher
        contentWidth: dropdown.fittedContentWidth(Style.space(320))
        contentHeight: dropdown.fittedContentHeight(col.implicitHeight)

        PanelKeyCatcher {
            id: keyCatcher
            anchors.fill: parent
            onCloseRequested: root.close()
            onTabRequested: function(direction) { root.switchPanel(direction) }
            onMoveRequested: function(dx, dy) {
                if (dy !== 0) root.moveCursor(dy)
                if (dx !== 0) {
                    if (dx < 0) root.collapseGroupUnderCursor()
                    else root.expandGroupUnderCursor()
                }
            }
            onActivateRequested: root.activateCursor()
            // Alt+Shift+1..3 launch the Nth pinned entry, oldest pinned first,
            // when the panel is already open. Alt+Shift+digits produce text
            // characters (! @ #), which PanelKeyCatcher routes here.
            onTextKey: function(text, modifiers) {
                if (!(modifiers & Qt.AltModifier) || !(modifiers & Qt.ShiftModifier)) return
                var map = { "!": 0, "@": 1, "#": 2 }
                var index = map[text]
                if (index === undefined) return
                var pinned = root.pinnedCommands
                if (index < pinned.length) root.launch(pinned[index].name)
            }

            Flickable {
                anchors.fill: parent
                contentWidth: width
                contentHeight: col.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: col
                    width: parent.width
                    spacing: Style.space(8)
                    topPadding: Style.space(12)
                    bottomPadding: Style.space(12)

                    PanelHero {
                        id: hero
                        width: parent.width
                        title: "Oshelly"
                        // Rendered by the shell itself, so strip and cap first.
                        meta: root.plain(root.statusText, 80)
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                        iconComponent: Component {
                            Text {
                                text: button.text
                                textFormat: Text.PlainText
                                color: root.statusIsError ? "#f44" : hero.foreground
                                font.family: hero.fontFamily
                                font.pixelSize: Style.font.displayLarge
                            }
                        }
                    }

                    // The hero has no room for a colour cue, so the failure is
                    // repeated here in text that can be read.
                    Text {
                        width: parent.width
                        visible: root.statusIsError
                        text: root.statusDetail
                        textFormat: Text.PlainText
                        color: "#f44"
                        font.family: Style.font.family
                        font.pixelSize: Style.font.bodySmall
                        wrapMode: Text.WordWrap
                    }

                    PanelSeparator { foreground: Color.foreground }

                    // -- Pinned section: only exists after the first right-click
                    Column {
                        width: parent.width
                        spacing: Style.space(6)
                        visible: root.pinnedCommands.length > 0

                        Item {
                            width: parent.width
                            height: Style.space(30)

                            PanelSectionHeader {
                                anchors.fill: parent
                                text: "Pinned"
                                foreground: Color.foreground
                                fontFamily: Style.font.family
                                fontSize: Style.font.subtitle
                                font.bold: true
                            }
                        }

                        Repeater {
                            model: root.pinnedRows
                            delegate: sectionRowDelegate
                        }
                    }

                    // -- Local section
                    Column {
                        width: parent.width
                        spacing: Style.space(6)

                        Item {
                            width: parent.width
                            height: Style.space(30)

                            PanelSectionHeader {
                                anchors.left: parent.left
                                anchors.right: localEditButton.left
                                anchors.rightMargin: root.columnGap
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Local"
                                foreground: Color.foreground
                                fontFamily: Style.font.family
                                fontSize: Style.font.subtitle
                                font.bold: true
                            }

                            Button {
                                id: localEditButton
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: root.closeColumnWidth
                                bordered: true
                                enabled: root.cliPath !== "" && !actionProcess.running
                                // U+F040 is fa-pencil in the bar font.
                                text: "\uf040"
                                tooltipText: "Edit the local config in your default editor"
                                onClicked: root.editConfig("local")
                            }
                        }

                        Repeater {
                            model: root.localRows
                            delegate: sectionRowDelegate
                        }

                        /*
                         * The empty state is the one place the config syntax
                         * is worth repeating. It names the actual path,
                         * because a panel that says "no commands configured"
                         * without saying where leaves the next step to be
                         * guessed.
                         */
                        Text {
                            width: parent.width
                            visible: root.loadedReady && !root.configError && root.localCommands.length === 0
                            text: "No commands configured yet.\n\n"
                                + "Add one per line to " + root.configPath + ":\n"
                                + "    Restart audio: systemctl --user restart pipewire\n\n"
                                + "Then open this panel again."
                            textFormat: Text.PlainText
                            color: Util.alpha(Color.foreground, 0.7)
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                            wrapMode: Text.WordWrap
                        }
                    }

                    // -- Shared section
                    Column {
                        width: parent.width
                        spacing: Style.space(6)

                        Item {
                            width: parent.width
                            height: Style.space(30)

                            PanelSectionHeader {
                                anchors.left: parent.left
                                anchors.right: sharedEditButton.left
                                anchors.rightMargin: root.columnGap
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Shared"
                                foreground: Color.foreground
                                fontFamily: Style.font.family
                                fontSize: Style.font.subtitle
                                font.bold: true
                            }

                            Button {
                                id: sharedEditButton
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: root.closeColumnWidth
                                bordered: true
                                enabled: root.cliPath !== "" && !actionProcess.running
                                text: "\uf040"
                                tooltipText: "Edit the shared config in your default editor"
                                onClicked: root.editConfig("shared")
                            }
                        }

                        Repeater {
                            model: root.sharedRows
                            delegate: sectionRowDelegate
                        }

                        Text {
                            width: parent.width
                            visible: root.loadedReady && !root.configError && root.sharedCommands.length === 0
                            text: "No shared commands yet.\n\n"
                                + "Add commands to " + root.sharedConfigPath
                                + " to keep scripts in sync across machines."
                            textFormat: Text.PlainText
                            color: Util.alpha(Color.foreground, 0.7)
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                            wrapMode: Text.WordWrap
                        }
                    }

                    Text {
                        width: parent.width
                        visible: root.commands.length > 0 && !root.statusIsError
                        text: "Click a command, or use the arrow keys and Enter. "
                            + "Right-click a command to pin or unpin it. "
                            + "Click a group header to fold or unfold its commands. "
                            + "The power button closes the terminal after a command; "
                            + "a window icon marks an AppImage, which opens no terminal."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }
    }
}
