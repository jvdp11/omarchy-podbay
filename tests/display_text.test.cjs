const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const vm = require("node:vm")
const root = path.join(__dirname, "..")
const lib = vm.createContext({})
vm.runInContext(fs.readFileSync(path.join(root, "DisplayText.js"), "utf8"), lib)

const name = "\u202e<img src=\"test\"> & AirPods"
assert.equal(lib.shared(name, 80), "\uff1cimg src=\"test\"\uff1e \uff06 AirPods")
assert.equal(lib.notificationTitle(name, 80), lib.shared(name, 80))
assert.equal(lib.notificationTitle("-demo", 80), "AirPods \u00b7 -demo")
assert.equal(lib.notificationTitle("", 80), "AirPods")
assert.equal(lib.clean("A".repeat(90), 80).length, 80)
assert.equal(lib.address("01:23:45:67:89:ab"), "01:23:45:67:89:AB")
assert.equal(lib.address("01:23:45:67:89:AB\n"), "")
assert.deepEqual(Array.from(lib.addresses(["01:23:45:67:89:ab", "bad", "01:23:45:67:89:AB"])),
                 ["01:23:45:67:89:AB"])
assert.equal(JSON.stringify(lib.seenTimes({ "01:23:45:67:89:ab": 10, "01:23:45:67:89:ac": 100 }, 50)),
             '{"01:23:45:67:89:AB":10}')

const source = fs.readFileSync(path.join(root, "Service.qml"), "utf8")
const sent = []
const service = vm.createContext({
    DisplayText: lib, notify: true, offerSeconds: 15,
    Quickshell: { execDetached: (argv) => sent.push(Array.from(argv)) },
    primary: { name, battery: {}, connected: true }
})
for (const fn of ["tooltipText", "notifyUser", "offerConnect"]) {
    const body = source.match(new RegExp(`^  function ${fn}\\([\\s\\S]*?^  }`, "m"))
    assert.ok(body, fn)
    vm.runInContext(body[0], service)
}
assert.equal(service.tooltipText(), lib.shared(name, 80) + " \u00b7 connected")
service.notifyUser(name, "Battery & charge")
assert.deepEqual(sent[0].slice(-2), [lib.shared(name, 80), "Battery \uff06 charge"])
service.offerConnect("01:23:45:67:89:ab", name)
assert.ok(sent[1].includes(lib.shared(name, 60) + " detected"))
assert.deepEqual(sent[1].slice(-2), ["--with", "01:23:45:67:89:AB"])
service.offerConnect("invalid", name)
service.notify = false
service.offerConnect("01:23:45:67:89:ab", name)
assert.equal(sent.length, 2)
