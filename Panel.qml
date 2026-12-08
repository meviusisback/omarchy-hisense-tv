import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "ActiveMark.js" as ActiveMark

// Hisense VIDAA TV remote in the Omarchy bar.
// Backend: scripts/vidaa.py — one singleton MQTT daemon owned by the CLI, a
// state file this widget watches, and one-shot CLI calls per key press. No
// socket, no long-lived child and no TV protocol in this file.
Panel {
  id: root

  moduleName: "meviusisback.hisense-tv"
  ipcTarget: "meviusisback.hisense-tv"
  manageIpc: false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Theme text colour. It belongs to the popup, which draws on its own card.
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  // The bar slot's ink and the surface it sits on. barInk is the shell's own
  // bar colour (Ui/WidgetButton.qml:12 takes bar.barForeground for every stock
  // widget), adapted to whatever is behind the bar; the theme foreground above
  // is light-on-light on a light bar and vanishes there.
  readonly property color barInk: bar ? bar.barForeground : Commons.Color.foreground
  // What the slot is drawn on, as far as the facade can tell: only an opaque bar
  // has a surface the plugin can name. The gate below is a clear bar's tell and
  // nothing else: `transparent` is set only for `background: "none"`
  // (plugins/bar/Bar.qml:841), or a configuration sets the fill below full alpha,
  // and both leave a wallpaper this plugin cannot see, so this stays transparent
  // there and the mark keeps the ink. A glassy bar is the blind spot: the shell
  // keeps it opaque (Bar.qml:841-845), its theme fill is taken as the surface, and
  // the tint can still be wrong over the wallpaper behind the glass. Both halves
  // are the reference implementation, ente-auth 062144b: this line
  // (BarWidget.qml:37-38) and the alpha gate in ActiveMark.js:48.
  readonly property color barSurface:
    bar && !bar.transparent && bar.background.a >= 0.99 ? bar.background : "transparent"
  // Shown mark: the accent's hue, walked toward the bar ink until it holds its
  // floor on the surface it lands on (ActiveMark.js). The accent alone is chosen
  // against the theme background, not the bar: 4.34:1 on catppuccin-latte,
  // 1.83:1 over a pale wallpaper under a clear bar, where the shown widget is
  // the one that disappears.
  readonly property color activeInk: ActiveMark.derive(root.accent, root.barInk, root.barSurface)
  readonly property bool barActive: root.tvOn && root.fresh
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Last good state. Never replaced by a malformed, oversized or expired
  // document: a stale cache would otherwise claim the TV is live forever.
  property var tv: ({
    available: false, power: "unknown", statetype: "", volume: null, muted: false,
    source: "", channel: "", app: "", apps: [], sources: [], written: 0, stale: true
  })
  property bool stateSeen: false
  property string statePath: ""
  property string errorCode: ""     // carried by the state document
  property string actionError: ""   // carried by the last control reply
  property bool busy: false
  property int pendingVolume: 0
  property string pendingKey: ""
  property var pendingRun: null

  readonly property bool barShowsStatus: String(root.setting("barDisplay", "Status")).toLowerCase() === "status"
  readonly property bool showVolume: root.setting("showVolume", true) === true
  readonly property string displayError: root.actionError !== "" ? root.actionError : root.errorCode
  readonly property bool tvOn: root.tv && root.tv.power === "on"
  readonly property var sources: (root.tv && root.tv.sources) || []
  readonly property var apps: (root.tv && root.tv.apps) || []
  readonly property bool fresh: root.stateSeen && !root.tv.stale && root.displayError === ""

  readonly property string subtitle: {
    if (root.displayError !== "") return root.codeText(root.displayError)
    if (!root.stateSeen) return "No data yet"
    if (!root.tvOn) return "Standby"
    if (root.tv.app) return root.tv.app
    if (root.tv.channel) return root.tv.channel
    return root.tv.source || "On"
  }

  function codeText(code) {
    switch (code) {
    case "pairing_required": return "Not paired — run vidaa.py pair"
    case "tv_identity_changed": return "TV certificate changed — re-pair"
    case "cert_permissions": return "Cert/key permissions (need 0600)"
    case "cert_invalid": return "Cert/key unusable"
    case "unsafe_dir": return "Unsafe config/state directory"
    case "tv_unreachable": return "TV unreachable"
    case "backend_error": return "Backend failed to start"
    case "bad_request": return "Rejected by the backend"
    default: return code
    }
  }

  function barText() {
    if (!root.barShowsStatus) return root.icoTV
    if (root.displayError !== "" || !root.stateSeen) return "TV"
    var text = root.tvOn ? (root.tv.app || root.tv.channel || "TV") : "TV"
    if (root.showVolume && root.tvOn && typeof root.tv.volume === "number") text += " " + root.tv.volume
    return text
  }

  // argv-only spawns with a cleared environment; the CLI resolves everything
  // it needs to absolute paths itself, so nothing here depends on PATH.
  function cliArgv(args) {
    var argv = ["/usr/bin/env", "-i", "HOME=" + (Quickshell.env("HOME") || "")]
    for (const name of ["XDG_RUNTIME_DIR", "XDG_STATE_HOME", "XDG_CONFIG_HOME"]) {
      const value = Quickshell.env(name) || ""
      if (value !== "") argv.push(name + "=" + value)
    }
    // The exec bit and shebang are not trusted: run the script through the
    // absolute interpreter, isolated (-I) and unbuffered (-u).
    return argv.concat(["/usr/bin/python3", "-I", "-u",
                        Qt.resolvedUrl("scripts/vidaa.py").toString().replace(/^file:\/\//, "")], args)
  }

  function readState() {
    var parsed
    try {
      parsed = JSON.parse(stateView.text() || "")
    } catch (e) {
      return
    }
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return
    // A document from a previous boot (or from a daemon that died hours ago)
    // is not live data. Leave stateSeen false so the fallback timer keeps
    // asking the CLI, which respawns the daemon.
    var stamp = typeof parsed.written === "number" ? parsed.written : parsed.updated
    var age = typeof stamp === "number" ? (Date.now() / 1000 - stamp) : Infinity
    if (age < 0 || age > 180) {
      root.stateSeen = false
      return
    }
    var next = {
      available: parsed.available === true,
      power: typeof parsed.power === "string" ? parsed.power : "unknown",
      statetype: typeof parsed.statetype === "string" ? parsed.statetype : "",
      volume: typeof parsed.volume === "number" ? parsed.volume : null,
      muted: parsed.muted === true,
      source: typeof parsed.source === "string" ? parsed.source : "",
      channel: typeof parsed.channel === "string" ? parsed.channel : "",
      app: typeof parsed.app === "string" ? parsed.app : "",
      apps: [],
      sources: [],
      written: typeof stamp === "number" ? stamp : 0,
      stale: parsed.stale === true || parsed.available !== true
    }
    if (Array.isArray(parsed.apps)) {
      for (const entry of parsed.apps.slice(0, 30)) {
        if (entry && typeof entry.name === "string" && typeof entry.appId === "string"
            && entry.name.length <= 64 && /^[A-Za-z0-9._-]{1,16}$/.test(entry.appId))
          next.apps.push({ name: entry.name, appId: entry.appId })
      }
    }
    if (Array.isArray(parsed.sources)) {
      for (const entry of parsed.sources.slice(0, 16)) {
        if (entry && typeof entry.id === "string" && typeof entry.label === "string"
            && /^[A-Za-z0-9._-]{1,16}$/.test(entry.id))
          next.sources.push({ id: entry.id, label: entry.label.slice(0, 32) })
      }
    }
    root.errorCode = typeof parsed.code === "string" ? parsed.code : ""
    if (next.stale && root.errorCode === "") root.errorCode = "tv_unreachable"
    root.tv = next
    root.stateSeen = true
  }

  // One action at a time: discrete presses are dropped while busy, volume and
  // D-pad input are coalesced so a fast wheel/tap burst is not lost.
  function start(args) {
    root.busy = true
    actionProc.command = root.cliArgv(args)
    actionProc.running = true
  }

  function run(args) {
    if (root.busy) {
      // One slot is enough: the last explicit press is what the user meant.
      root.pendingRun = args
      return
    }
    root.start(args)
  }

  function queueVolume(step) {
    root.pendingVolume += step
    root.pump()
  }

  function queueKey(name) {
    root.pendingKey = name
    root.pump()
  }

  function pump() {
    if (root.busy) return
    if (root.pendingRun !== null) {
      var args = root.pendingRun
      root.pendingRun = null
      root.start(args)
      return
    }
    if (root.pendingVolume !== 0) {
      var step = root.pendingVolume
      root.pendingVolume = 0
      root.start(["vol", step > 0 ? "up" : "down"])
      return
    }
    if (root.pendingKey !== "") {
      var name = root.pendingKey
      root.pendingKey = ""
      root.start(["key", name])
    }
  }

  function key(name) { root.queueKey(name) }
  function volume(action) {
    if (action === "up") root.queueVolume(1)
    else if (action === "down") root.queueVolume(-1)
    else root.run(["vol", action])
  }
  function setSource(id) { root.run(["source", id]) }
  function launch(appId) { root.run(["app", appId]) }
  function power() { root.run(["power"]) }

  IpcHandler {
    target: "meviusisback.hisense-tv"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.run(["status"]) }
  }

  // The CLI validates the runtime/state dirs and prints the path it will use;
  // this widget never derives one from an environment variable itself.
  Process {
    id: statePathProc
    command: root.cliArgv(["state-path"])
    running: true
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          const parsed = JSON.parse(text || "{}")
          if (parsed && parsed.ok === true && typeof parsed.path === "string"
              && parsed.path.startsWith("/")) root.statePath = parsed.path
        } catch (e) { /* keep trying via the fallback timer */ }
      }
    }
  }

  FileView {
    id: stateView
    path: root.statePath
    watchChanges: true
    printErrors: false
    onLoadFailed: {
      // The daemon unlinks the file on shutdown, so a missing document after
      // a successful load means "backend gone", not "keep showing the cache".
      if (!root.stateSeen) return
      root.stateSeen = false
      root.errorCode = root.errorCode || "tv_unreachable"
      root.tv = Object.assign({}, root.tv, { stale: true })
    }
    onLoaded: root.readState()
    // text() is stale inside the change signal, so reload() first.
    onFileChanged: reload()
  }

  // The document is only re-evaluated when it changes, so a daemon that died
  // (or a file deleted on shutdown) needs an explicit age check to stop being
  // shown as live.
  Timer {
    interval: 30000
    repeat: true
    running: true
    onTriggered: {
      if (!root.stateSeen) return
      var stamp = root.tv.written || 0
      if (stamp > 0 && Date.now() / 1000 - stamp < 120) return
      root.stateSeen = false
      root.tv = Object.assign({}, root.tv, { stale: true })
      root.run(["status"])
    }
  }

  // Only while no fresh state exists: re-ask for the path and refresh, slowly.
  // This is also what starts the daemon after a reboot.
  Timer {
    interval: 30000
    repeat: true
    running: !root.stateSeen || root.displayError !== ""
    onTriggered: {
      if (root.statePath === "") statePathProc.running = true
      root.run(["status"])
    }
  }

  Process {
    id: actionProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          const parsed = JSON.parse(text || "{}")
          if (parsed && parsed.ok === false) root.actionError = String(parsed.code || "bad_request")
          else if (parsed && parsed.ok === true) root.actionError = ""
          else root.actionError = "backend_error"
        } catch (e) {
          root.actionError = "backend_error"
        }
      }
    }
    onExited: function(exitCode) {
      root.busy = false
      if (exitCode !== 0 && root.actionError === "") root.actionError = "backend_error"
      root.pump()
      stateView.reload()
    }
  }

  // ---------------- bar button ----------------
  // WidgetButton, not BarIconButton: the status chip is a label, and
  // BarIconButton's fixed icon slot clips any text to one glyph.
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText()
    tooltipText: "Hisense TV: " + root.subtitle
    active: root.barActive
    useActiveColor: true
    activeColor: root.activeInk
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.run(["status"])
      else root.toggle()
    }
    onWheelMoved: function(delta) {
      if (!root.tvOn) return
      root.queueVolume(delta > 0 ? 1 : -1)
    }
  }

  // The bar's own open-panel mark (plugins/bar/Bar.qml:3344-3371): a rounded
  // dash on the slot's inner edge, the vocabulary the bar already uses for a
  // module that is up. Same geometry, drawn in the derived mark colour — and it
  // is a shape, so "TV on" still reads where the tint has fallen back to the bar
  // ink on a clear bar. On a glassy bar the shape shares the tint's blind spot.
  Rectangle {
    id: openMark

    readonly property int inset: Style.space(2)

    visible: opacity > 0
    opacity: root.barActive ? 0.9 : 0
    color: root.activeInk
    radius: Math.min(width, height) / 2
    width: root.bar && root.bar.vertical
      ? Style.space(2)
      : Math.max(Style.space(10), Math.round(root.width * 0.55))
    height: root.bar && root.bar.vertical
      ? Math.max(Style.space(10), Math.round(root.height * 0.55))
      : Style.space(2)
    x: root.bar && root.bar.vertical
      ? (root.bar.position === "left" ? parent.width - width - inset : inset)
      : Math.floor((parent.width - width) / 2)
    y: root.bar && root.bar.vertical
      ? Math.floor((parent.height - height) / 2)
      : (root.bar && root.bar.position === "top" ? parent.height - height - inset : inset)
    z: 50

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(120) }
    }
  }

  // ---------------- remote panel ----------------
  // Icon tokens are Nerd Font Material Design glyphs, the same family the
  // built-in panels use for their action rows.
  readonly property string icoPower: String.fromCodePoint(0xf0425)
  readonly property string icoVolUp: String.fromCodePoint(0xf075d)
  readonly property string icoVolDown: String.fromCodePoint(0xf075e)
  readonly property string icoMute: String.fromCodePoint(0xf075f)
  readonly property string icoVolume: String.fromCodePoint(0xf057e)
  readonly property string icoMuted: String.fromCodePoint(0xf0581)
  readonly property string icoHome: String.fromCodePoint(0xf02dc)
  readonly property string icoMenu: String.fromCodePoint(0xf035c)
  readonly property string icoCheck: String.fromCodePoint(0xf012c)
  readonly property string icoTV: String.fromCodePoint(0xf0502)
  readonly property string icoUp: String.fromCodePoint(0xf0143)
  readonly property string icoDown: String.fromCodePoint(0xf0140)
  readonly property string icoLeft: String.fromCodePoint(0xf0141)
  readonly property string icoRight: String.fromCodePoint(0xf0142)
  readonly property string icoApps: String.fromCodePoint(0xf003b)
  readonly property real tile: Style.space(46)

  function setVolume(level) {
    var value = Math.max(0, Math.min(100, Math.round(Number(level) || 0)))
    root.run(["vol", "set", String(value)])
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: Style.space(380)
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(660))

    content: PanelKeyCatcher {
      id: keyCatcher
      implicitHeight: column.implicitHeight
      onCloseRequested: root.close()
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) root.queueKey(dy < 0 ? "KEY_UP" : "KEY_DOWN")
        else if (dx !== 0) root.queueKey(dx < 0 ? "KEY_LEFT" : "KEY_RIGHT")
      }
      onActivateRequested: root.queueKey("KEY_OK")

      ColumnLayout {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.spacing.lg

        // ---- hero: device icon, what is on screen, on/standby pill ----
        PanelHero {
          Layout.fillWidth: true
          title: "Hisense TV"
          meta: root.subtitle
          detail: root.tvOn && root.fresh ? "ON" : "OFF"
          iconComponent: Component {
            BorderSurface {
              implicitWidth: root.tile
              implicitHeight: root.tile
              radius: Style.cornerRadius
              color: Style.selectedFillFor(root.foreground, root.accent)
              borderSpec: Border.controlSpec("normal", root.foreground, root.accent)
              Text {
                anchors.centerIn: parent
                text: root.icoTV
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.iconLarge
                textFormat: Text.PlainText
              }
            }
          }
        }

        // ---- power + volume card ----
        BorderSurface {
          Layout.fillWidth: true
          Layout.preferredHeight: controlsRow.implicitHeight + Style.spacing.md * 2
          radius: Style.cornerRadius
          color: "transparent"
          borderSpec: Border.controlSpec("normal", root.foreground, root.accent)

          RowLayout {
            id: controlsRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Style.spacing.md
            anchors.rightMargin: Style.spacing.md
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.sm

            Button {
              implicitWidth: root.tile
              implicitHeight: root.tile
              bordered: true
              iconText: root.icoPower
              iconSize: Style.font.iconLarge
              tooltipText: root.tvOn ? "Power off" : "Power on"
              foreground: root.foreground
              active: root.tvOn
              onClicked: root.power()
            }

            Button {
              implicitWidth: root.tile
              implicitHeight: root.tile
              bordered: true
              iconText: root.tv.muted ? root.icoMuted : root.icoVolume
              iconSize: Style.font.iconLarge
              tooltipText: root.tv.muted ? "Unmute" : "Mute"
              foreground: root.foreground
              active: root.tv.muted === true
              onClicked: root.run(["vol", "mute"])
            }

            PanelSlider {
              id: volumeSlider
              Layout.fillWidth: true
              bar: root.bar
              minimum: 0
              maximum: 100
              step: 1
              integer: true
              value: typeof root.tv.volume === "number" ? root.tv.volume : 0
              opacity: root.tvOn ? 1 : 0.5
              enabled: root.tvOn
              onReleased: function(v) { root.setVolume(v) }
              onRightClicked: root.run(["vol", "mute"])
            }

            Text {
              text: root.tvOn ? String(Math.round(volumeSlider.liveValue)) : "\u2013"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              horizontalAlignment: Text.AlignRight
              Layout.preferredWidth: Style.space(28)
              textFormat: Text.PlainText
            }
          }
        }

        // ---- D-pad ----
        GridLayout {
          Layout.alignment: Qt.AlignHCenter
          columns: 3
          rowSpacing: Style.spacing.xs
          columnSpacing: Style.spacing.xs

          Item { implicitWidth: root.tile; implicitHeight: root.tile }
          Button {
            implicitWidth: root.tile
            implicitHeight: root.tile
            bordered: true
            iconText: root.icoUp
            iconSize: Style.font.iconLarge
            tooltipText: "Up"
            foreground: root.foreground
            onClicked: root.key("KEY_UP")
          }
          Item { implicitWidth: root.tile; implicitHeight: root.tile }

          Button {
            implicitWidth: root.tile
            implicitHeight: root.tile
            bordered: true
            iconText: root.icoLeft
            iconSize: Style.font.iconLarge
            tooltipText: "Left"
            foreground: root.foreground
            onClicked: root.key("KEY_LEFT")
          }
          Button {
            implicitWidth: root.tile
            implicitHeight: root.tile
            bordered: true
            text: "OK"
            foreground: root.foreground
            onClicked: root.key("KEY_OK")
          }
          Button {
            implicitWidth: root.tile
            implicitHeight: root.tile
            bordered: true
            iconText: root.icoRight
            iconSize: Style.font.iconLarge
            tooltipText: "Right"
            foreground: root.foreground
            onClicked: root.key("KEY_RIGHT")
          }

          Item { implicitWidth: root.tile; implicitHeight: root.tile }
          Button {
            implicitWidth: root.tile
            implicitHeight: root.tile
            bordered: true
            iconText: root.icoDown
            iconSize: Style.font.iconLarge
            tooltipText: "Down"
            foreground: root.foreground
            onClicked: root.key("KEY_DOWN")
          }
          Item { implicitWidth: root.tile; implicitHeight: root.tile }
        }

        // ---- navigation tiles ----
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.sm

          Button {
            Layout.fillWidth: true
            implicitHeight: root.tile
            bordered: true
            iconText: root.icoLeft
            text: "Back"
            foreground: root.foreground
            onClicked: root.key("KEY_RETURNS")
          }
          Button {
            Layout.fillWidth: true
            implicitHeight: root.tile
            bordered: true
            iconText: root.icoHome
            text: "Home"
            foreground: root.foreground
            onClicked: root.key("KEY_HOME")
          }
          Button {
            Layout.fillWidth: true
            implicitHeight: root.tile
            bordered: true
            iconText: root.icoMenu
            text: "Menu"
            foreground: root.foreground
            onClicked: root.key("KEY_MENU")
          }
        }

        PanelSectionHeader { Layout.fillWidth: true; text: "Inputs" }
        Flow {
          Layout.fillWidth: true
          spacing: Style.spacing.sm
          Repeater {
            model: root.sources
            delegate: Button {
              required property var modelData
              text: String(modelData.label || modelData.id || "")
              foreground: root.foreground
              bordered: true
              active: root.tv.source === modelData.id
              onClicked: root.setSource(String(modelData.id))
            }
          }
        }

        PanelSectionHeader { Layout.fillWidth: true; text: "Apps" }
        Flow {
          Layout.fillWidth: true
          spacing: Style.spacing.sm
          Repeater {
            model: root.apps
            delegate: Button {
              required property var modelData
              text: String(modelData.name || "")
              foreground: root.foreground
              bordered: true
              onClicked: root.launch(String(modelData.appId))
            }
          }
        }

        Text {
          Layout.fillWidth: true
          visible: root.displayError !== ""
          text: root.displayError === "pairing_required"
            ? "Pair first: scripts/vidaa.py pair --cert <cert.pem> --key <key.pem>"
            : root.codeText(root.displayError)
          color: bar ? bar.urgent : Commons.Color.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.Wrap
          textFormat: Text.PlainText
        }
      }
    }
  }
}
