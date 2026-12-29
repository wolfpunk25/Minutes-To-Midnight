const fs = require("node:fs");
const path = require("node:path");
const assets = fs.readdirSync(path.join(__dirname, "../assets"))
  .filter(name => !name.startsWith(".") && /\.(png|wav)$/.test(name))
  .sort();
fs.writeFileSync(path.join(__dirname, "assets.json"), JSON.stringify(assets, null, 2) + "\n");
