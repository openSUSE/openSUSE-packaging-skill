const cp = require("child_process");
const t = "tea"; cp.execFileSync(t, ["pulls", "close", "3"]);
