import QtQuick
import Quickshell
import Quickshell.Io
import "DisplayText.js" as DisplayText

// Owns Podbay's state, once for all bars/monitors. Runs bin/podbay-daemon
// (BlueZ + AAP) and talks JSON lines with it: state in, commands out.
//
//   prefs  ~/.config/omarchy/omarchy-podbay.json
//          {autoConnect, autoPair, notify, useOutput, useMic, order, manualOnly, lastSeen}
//
// A pair that appears is never connected by itself: the daemon sends an
// "offer" and offerConnect() asks with a notification (Connect / Ignore). No
// answer is a no; the panel still connects it by hand.
Item {
  id: root

  property var shell: null
  property var manifest: null
  property var barWidgetRegistry: null
  property var pluginRegistry: null

  readonly property string home: String(Quickshell.env("HOME") || "")
  readonly property string prefsPath: home + "/.config/omarchy/omarchy-podbay.json"
  readonly property string themePath: home + "/.local/state/omarchy/current/theme/colors.toml"
  readonly property string binDir: decodeURIComponent(String(Qt.resolvedUrl("bin")).replace(/^file:\/\//, ""))

  // ---- State from the daemon ------------------------------------------------
  property var devices: []      // paired AirPods
  property var pairable: []     // unpaired AirPods in pairing mode
  property var nearby: []       // proximity adverts (case open / Max out)
  property var adapter: ({ present: false, powered: false, discovering: false })
  property real pairUntil: 0
  property var inPairingMode: []  // pairs that broadcast "pairing mode" right now
  property string error: ""
  property bool daemonUp: false
  property real daemonStartedAt: 0
  property int restartDelay: 5000      // ms before the next daemon respawn
  property string daemonError: ""
  property real now: Date.now() / 1000

  // ---- Preferences ------------------------------------------------------------
  property bool autoConnect: true   // ask to connect when a pair appears
  property bool autoPair: false
  property bool notify: true
  property bool useOutput: true   // sound to the AirPods when they connect
  property bool useMic: true      // and their microphone
  property bool soundReactive: true  // pixels dance to the music (panel open only)
  property string earPause: "one"  // pause media when one bud comes out | both | off
  property bool barPercent: true   // battery percentage beside the bar icon
  property int openPanels: 0
  readonly property bool panelOpen: openPanels > 0
  property var levels: []         // 8 bands 0..1 from bin/podbay-levels
  property var order: []          // addresses, most preferred first
  property var manualOnly: []     // addresses we never ask about
  property var lastSeen: ({})     // address -> epoch of last connection
  property bool prefsReady: false

  // ---- Theme palette (colors.toml), for the pixel art -------------------------
  property var themeColors: ({})

  // ---- Derived ------------------------------------------------------------------
  readonly property var connected: devices.filter(function(d) { return d.connected })
  // The pair the bar shows: connected first, then one that is nearby, then any.
  readonly property var primary: {
    if (connected.length) return connected[0]
    for (var i = 0; i < devices.length; i++) if (devices[i].nearby) return devices[i]
    return devices.length ? devices[0] : null
  }
  readonly property var newNearby: nearby.filter(function(n) { return !n.paired })
  readonly property bool lookingForPair: pairUntil > now
  readonly property bool pairing: pairable.some(function(p) { return p.pairing }) || inPairingMode.length > 0

  // ---- Public API (bar widgets, panel, IPC) -------------------------------------

  function send(obj) {
    if (!daemon.running) return
    daemon.write(JSON.stringify(obj) + "\n")
  }

  function setMode(address, mode) { send({ cmd: "mode", address: address, mode: mode }) }
  function setControl(address, name, on) { send({ cmd: "control", address: address, name: name, on: !!on }) }
  function setAdaptiveLevel(address, level) { send({ cmd: "adaptiveLevel", address: address, level: Math.round(level) }) }
  function hasFeature(dev, name) { return !!dev && Array.isArray(dev.features) && dev.features.indexOf(name) >= 0 }
  function connectDevice(address) { send({ cmd: "connect", address: address }) }
  // Yes to the "detected, connect?" notification. Only a pair the daemon
  // offered is connected, so a stray IPC call can't connect anything else.
  function acceptOffer(address) {
    var valid = DisplayText.address(address)
    if (valid) send({ cmd: "accept", address: valid })
  }

  readonly property int offerSeconds: 15

  // "AirPods Max 2 detected · Connect?" with Connect and Ignore. It goes away
  // by itself after offerSeconds, which counts as Ignore.
  function offerConnect(address, title) {
    address = DisplayText.address(address)
    if (!notify || !address) return
    Quickshell.execDetached(["omarchy-notification-send", "-g", "󰋋", "-t", String(offerSeconds * 1000), "--transient",
      DisplayText.notificationTitle(title, 60) + " detected", "Connect?",
      "--action", "Connect", "omarchy-shell", "jvdp.podbay", "accept",
      "--action", "Ignore", "true",
      "--with", String(address)])
  }
  function disconnectDevice(address) { send({ cmd: "disconnect", address: address }) }
  function pairDevice(address) { send({ cmd: "pair", address: address }) }
  function forgetDevice(address) { send({ cmd: "forget", address: address }) }
  onPanelOpenChanged: send({ cmd: "watch", on: panelOpen })
  function lookForPair(seconds) { send({ cmd: "pairwindow", seconds: seconds || 60 }) }
  function clearError() { send({ cmd: "clearerror" }) }
  function routeAudio(address) { send({ cmd: "route", address: address }) }

  // The saved order, plus paired pairs it doesn't mention yet (at the end).
  function effectiveOrder() {
    var out = order.filter(function(a) { return devices.some(function(d) { return d.address === a }) })
    devices.forEach(function(d) { if (out.indexOf(d.address) < 0) out.push(d.address) })
    return out
  }

  function moveDevice(address, delta) {
    var o = effectiveOrder(), i = o.indexOf(address), j = i + delta
    if (i < 0 || j < 0 || j >= o.length) return
    o.splice(i, 1)
    o.splice(j, 0, address)
    order = o
    savePrefs()
    sendSettings()
  }

  function setDeviceAuto(address, on) {
    var m = manualOnly.filter(function(a) { return a !== address })
    if (!on) m.push(address)
    manualOnly = m
    savePrefs()
    sendSettings()
  }

  function lastSeenText(address) {
    var t = Number(lastSeen[address] || 0)
    if (!t) return "never connected here"
    var mins = Math.round((Date.now() / 1000 - t) / 60)
    if (mins < 2) return "just now"
    if (mins < 60) return mins + " min ago"
    if (mins < 60 * 24) return Math.round(mins / 60) + " h ago"
    return Math.round(mins / 1440) + " days ago"
  }

  // How to wake / pair a given kind, in words.
  function wakeHint(kind) {
    if (kind === "max") return "take the Max out of its case"
    if (kind === "pro" || kind === "buds") return "open the case"
    return "open the case or take the Max out"
  }
  function pairHint(kind) {
    if (kind === "max") return "Hold the noise control button until the light flashes white"
    if (kind === "pro" || kind === "buds") return "Open the case and hold the button on the back until the light flashes white"
    return "Open the case and hold its button (AirPods Max: the noise control button) until the light flashes white"
  }
  // The kind all your AirPods share, or "" when you have different ones.
  readonly property string commonKind: {
    var kinds = {}
    devices.forEach(function(d) { kinds[d.kind] = true })
    nearby.forEach(function(n) { kinds[n.kind] = true })
    var k = Object.keys(kinds)
    return k.length === 1 ? k[0] : ""
  }
  function powerOn() { send({ cmd: "power", on: true }) }

  // Next mode in the device's own list, skipping "off" (as the stem/button does).
  function cycleMode(dev) {
    dev = dev || primary
    if (!dev || !dev.connected || !dev.modes || !dev.modes.length) return
    var order = dev.modes.filter(function(m) { return m !== "off" })
    if (!order.length) return
    var i = order.indexOf(dev.mode)
    setMode(dev.address, order[(i + 1) % order.length])
  }

  function toggleConnection(dev) {
    dev = dev || primary
    if (!dev) return
    if (dev.connected) disconnectDevice(dev.address)
    else connectDevice(dev.address)
  }

  function setPref(name, value) {
    root[name] = value
    savePrefs()
    sendSettings()
  }

  function modeLabel(mode) {
    return ({ anc: "Noise Cancellation", transparency: "Transparency", adaptive: "Adaptive", off: "Off" })[mode] || ""
  }

  function modeShort(mode) {
    return ({ anc: "ANC", transparency: "Transparency", adaptive: "Adaptive", off: "Off" })[mode] || ""
  }

  // Lowest battery among the parts in use (buds, or the single Max battery).
  function batteryLevel(dev) {
    if (!dev || !dev.battery) return -1
    var b = dev.battery
    var vals = ["single", "left", "right"].map(function(k) { return b[k] }).filter(function(v) { return v !== null && v !== undefined })
    return vals.length ? Math.min.apply(null, vals) : -1
  }

  // A bud or the Max at 20 % or less and not charging (the case doesn't count):
  // the bar icon turns the urgent colour.
  function batteryLow(dev) {
    if (!dev || !dev.battery) return false
    var b = dev.battery, c = dev.charging || {}
    return ["single", "left", "right"].some(function(k) {
      return typeof b[k] === "number" && b[k] <= 20 && !c[k]
    })
  }
  readonly property bool lowBattery: !!primary && primary.connected && batteryLow(primary)

  function statusText() {
    var d = primary
    if (!d) return newNearby.length ? newNearby[0].model + " nearby" : "No AirPods"
    var parts = [d.name, d.connected ? "connected" : (d.nearby ? "nearby" : "not connected")]
    var lvl = batteryLevel(d)
    if (lvl >= 0) parts.push((d.batteryApprox ? "~" : "") + lvl + "%")
    if (d.connected && d.mode) parts.push(modeLabel(d.mode))
    return parts.join(" · ")
  }

  // Bar tooltip: name and state, then each battery, then the mode.
  function tooltipText() {
    var d = primary
    if (!d) return DisplayText.shared(statusText(), 100)
    var lines = [DisplayText.shared(d.name, 80) + " · " + (d.connected ? "connected" : (d.nearby ? "nearby" : "not connected"))]
    var b = d.battery || {}, c = d.charging || {}, parts = []
    var names = { single: d.kind === "max" ? "Battery" : "Buds", left: "L", right: "R", case: "Case" }
    ;["single", "left", "right", "case"].forEach(function(k) {
      if (typeof b[k] === "number") parts.push(names[k] + " " + (d.batteryApprox ? "~" : "") + b[k] + "%" + (c[k] ? " ⚡" : ""))
    })
    if (parts.length) lines.push(parts.join("  "))
    if (d.connected && d.mode) lines.push(modeLabel(d.mode)
      + (d.mode === "adaptive" && typeof d.adaptiveLevel === "number" ? " · " + d.adaptiveLevel + "%" : ""))
    return lines.join("\n")
  }

  // ---- Internals ------------------------------------------------------------------

  function sendSettings() {
    send({ cmd: "settings", autoConnect: autoConnect, autoPair: autoPair, useOutput: useOutput, useMic: useMic,
           earPause: earPause, order: effectiveOrder(), manualOnly: manualOnly })
  }

  function savePrefs() {
    if (!prefsReady || home === "") return
    prefsFile.setText(JSON.stringify({
      autoConnect: autoConnect, autoPair: autoPair, notify: notify, useOutput: useOutput, useMic: useMic,
      order: order, manualOnly: manualOnly, lastSeen: lastSeen, soundReactive: soundReactive,
      earPause: earPause, barPercent: barPercent
    }, null, 2) + "\n")
  }

  function loadPrefs(text) {
    if (text.length > 65536) return
    var p = {}
    try { p = JSON.parse(text) } catch (e) { p = {} }
    if (!p || typeof p !== "object" || Array.isArray(p)) return
    if (typeof p.autoConnect === "boolean") autoConnect = p.autoConnect
    // Legacy autoPair settings cannot approve an unknown Bluetooth device.
    autoPair = false
    if (typeof p.notify === "boolean") notify = p.notify
    if (typeof p.useOutput === "boolean") useOutput = p.useOutput
    if (typeof p.useMic === "boolean") useMic = p.useMic
    if (typeof p.soundReactive === "boolean") soundReactive = p.soundReactive
    if (["one", "both", "off"].indexOf(p.earPause) >= 0) earPause = p.earPause
    if (typeof p.barPercent === "boolean") barPercent = p.barPercent
    if (Array.isArray(p.order)) order = DisplayText.addresses(p.order)
    if (Array.isArray(p.manualOnly)) manualOnly = DisplayText.addresses(p.manualOnly)
    lastSeen = DisplayText.seenTimes(p.lastSeen, Date.now() / 1000)
    sendSettings()
  }

  function loadTheme(text) {
    var out = {}
    String(text).split("\n").forEach(function(line) {
      var m = line.match(/^\s*([a-z_]+)\s*=\s*"(#[0-9a-fA-F]{6})"/)
      if (m) out[m[1]] = m[2]
    })
    themeColors = out
  }

  property var lastConnected: ({})

  function notifyUser(title, body, urgency) {
    if (!notify) return
    Quickshell.execDetached(["omarchy-notification-send", "-g", "󰋋", "-u", urgency || "normal",
      DisplayText.notificationTitle(title, 80), DisplayText.shared(body, 160)])
  }

  function partName(part) {
    return ({ left: "Left AirPod", right: "Right AirPod", case: "Case", single: "Battery" })[part] || "Battery"
  }

  function onState(s) {
    var before = lastConnected
    devices = Array.isArray(s.devices) ? s.devices : []
    pairable = Array.isArray(s.pairable) ? s.pairable : []
    nearby = Array.isArray(s.nearby) ? s.nearby : []
    adapter = s.adapter || adapter
    pairUntil = Number(s.pairUntil) || 0
    inPairingMode = Array.isArray(s.inPairingMode) ? s.inPairingMode : []
    error = String(s.error || "")

    var nowConnected = {}
    devices.forEach(function(d) {
      if (!d.connected) return
      nowConnected[d.address] = true
      if (!before[d.address]) {
        var seen = {}
        for (var k in lastSeen) seen[k] = lastSeen[k]
        var now = Math.floor(Date.now() / 1000)
        seen[d.address] = now
        lastSeen = DisplayText.seenTimes(seen, now)
        savePrefs()
        var lvl = batteryLevel(d)
        notifyUser(d.name, "Connected" + (lvl >= 0 ? " · " + lvl + "%" : ""))
      }
    })
    lastConnected = nowConnected
    // Unpaired AirPods nearby are usually someone else's: no notification.
    // Only a pair put in pairing mode (onEvent) is treated as yours.
  }

  function onEvent(e) {
    if (e.event === "offer") offerConnect(e.address, e.title)
    else if (e.event === "paired") notifyUser(String(e.title || "AirPods"), "Paired")
    else if (e.event === "lowbattery")
      notifyUser(String(e.title || "AirPods") + " · low battery",
                 partName(e.part) + " at " + Math.max(0, Math.min(100, Number(e.level) || 0)) + "%", "critical")
    else if (e.event === "dropped")
      notifyUser(String(e.title || "AirPods") + " disconnected", "Lost while you were wearing them")
    else if (e.event === "pairingmode")
      notifyUser(String(e.title || "AirPods") + " in pairing mode",
                 autoPair ? "Pairing them here…" : "Open Podbay to pair them")
  }

  Process {
    id: daemon
    command: ["python3", root.binDir + "/podbay-daemon"]
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) {
        var msg
        try { msg = JSON.parse(line) } catch (e) { return }
        if (!msg || typeof msg !== "object") return
        if (msg.type === "state") root.onState(msg)
        else if (msg.type === "event") root.onEvent(msg)
      }
    }
    stderr: SplitParser {
      onRead: function(line) {
        if (line.indexOf("bluez unavailable") >= 0) root.daemonError = "Bluetooth service not running"
        console.log("[jvdp.podbay]", line)
      }
    }
    onStarted: {
      root.sendSettings()
      root.send({ cmd: "watch", on: root.panelOpen })
    }
    onRunningChanged: {
      root.daemonUp = running
      if (running) {
        root.daemonError = ""
        root.daemonStartedAt = Date.now()
      } else {
        if (Date.now() - root.daemonStartedAt > 30000) root.restartDelay = 5000   // it stayed up: start over
        restartTimer.interval = root.restartDelay
        root.restartDelay = Math.min(60000, root.restartDelay * 2)
        restartTimer.start()
      }
    }
  }

  // The daemon exits when BlueZ restarts or the adapter vanishes: retry, waiting
  // longer each time (5 s up to 60 s) while it keeps failing, e.g. Bluetooth off.
  Timer {
    id: restartTimer
    interval: 5000
    onTriggered: daemon.running = true
  }

  Timer {
    interval: 1000
    running: root.lookingForPair
    repeat: true
    onTriggered: root.now = Date.now() / 1000
  }
  onPairUntilChanged: now = Date.now() / 1000

  FileView {
    id: prefsFile
    path: root.prefsPath
    printErrors: false
    atomicWrites: true
    onLoaded: {
      root.loadPrefs(text())
      root.startDaemon()
    }
    onLoadFailed: root.startDaemon()
  }

  FileView {
    id: themeFile
    path: root.themePath
    printErrors: false
    watchChanges: true
    onLoaded: root.loadTheme(text())
    onFileChanged: reload()
  }

  // Sound levels, only while someone can see them.
  Process {
    id: levelsProc
    command: ["python3", root.binDir + "/podbay-levels"]
    running: root.soundReactive && root.panelOpen && root.connected.length > 0
    stdout: SplitParser {
      onRead: function(line) {
        var v = line.trim().split(" ").map(Number)
        if (v.length === 8 && v.every(function(x) { return x >= 0 && x <= 1 })) root.levels = v
      }
    }
    onRunningChanged: if (!running) root.levels = []
  }

  function startDaemon() {
    if (prefsReady) return
    prefsReady = true
    daemon.running = true
  }

  Component.onCompleted: {
    if (root.home === "") { root.startDaemon(); return }
    prefsFile.reload()
    themeFile.reload()
  }

  // omarchy-shell jvdp.podbay <method> [args]
  IpcHandler {
    target: "jvdp.podbay"

    function status(): string {
      return JSON.stringify({ text: root.statusText(), devices: root.devices, nearby: root.nearby })
    }
    function mode(m: string): void { if (root.primary) root.setMode(root.primary.address, m) }
    function cycle(): void { root.cycleMode() }
    function toggle(): void { root.toggleConnection() }
    function accept(address: string): void { root.acceptOffer(address) }
    function pair(): void { root.lookForPair(90) }
  }
}
