// Loads the shipped ActiveMark.js the way the shell does, for the node tests.
//
// QML runs it as a script with Qt in scope; node cannot parse the QML-only
// `.pragma library` line and has no Qt, so the line is dropped and `Qt.rgba` is
// stubbed. The functions under test are the file's own — never a copy.

const fs = require("node:fs")
const path = require("node:path")
const vm = require("node:vm")

const FILE = path.join(__dirname, "..", "ActiveMark.js")

module.exports = function loadActiveMark() {
  const source = fs.readFileSync(FILE, "utf8").replace(/^\.pragma library\s*$/m, "")
  const sandbox = {
    Qt: {
      rgba: function (r, g, b, a) {
        return { r: r, g: g, b: b, a: a }
      }
    }
  }
  vm.createContext(sandbox)
  vm.runInContext(source, sandbox, { filename: FILE })
  return sandbox
}
