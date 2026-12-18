// Bundled at setup with the upstream Dizione implementation and local data.
// The runtime is JavaScriptCore. It has no Node, filesystem or network APIs.
import { Phonemizer } from "./dizione/engine.js";
import { Model } from "./dizione/g2p.js";
import { DATA } from "./dizione/tables.js";
import { SYMBOLS } from "./dizione/symbols.js";
import { utterancesOf } from "./text.js";
import lexicon from "./data/lexicon.tsv";
import align from "./data/align.json";
import homographs from "./data/homographs.json";
import settings from "./data/g2p.json";
import config from "./data/model.json";

if (config.sample_rate !== 24000 || JSON.stringify(SYMBOLS) !== JSON.stringify(config.symbols)) {
  throw new Error("Incompatible phoneme inventory");
}

for (const name of ["abbreviations", "chat", "endings", "exceptions", "function_words",
                    "homograph_fixes", "homograph_rules", "letters", "phrases", "units"]) {
  DATA[name + ".txt"] = require("./data/" + name + ".txt");
}

// The pinned grapheme-to-phoneme network contains little-endian float32
// tensors in NumPy v1 format. Decode each once, including the original shape.
const tensors = new Map();
function tensor(name) {
  if (!tensors.has(name)) {
    const bytes = require("./g2p/" + name + ".npy");
    const offset = 10 + bytes[8] + 256 * bytes[9];
    const header = String.fromCharCode(...bytes.subarray(10, offset));
    const shape = header.match(/'shape': \(([^)]+)\)/)[1].split(",").map(Number).filter(Boolean);
    const data = new Float32Array(bytes.buffer, bytes.byteOffset + offset);
    if (!header.includes("'<f4'") || shape.reduce((a, b) => a * b, 1) !== data.length) {
      throw new Error("Incompatible pronunciation tensor");
    }
    tensors.set(name, { shape, data });
  }
  return tensors.get(name);
}

const dictionary = new Map(lexicon.trim().split("\n").map(row => row.split("\t")));
const engine = new Phonemizer({ lexicon: dictionary, align, homographs, model: new Model(settings, tensor) });

export function chunks(text) {
  // Keep the word cache from retaining previous replies.
  engine.cache.clear();
  try {
    return utterancesOf(text, engine, 300).map(({ ids, stress }) => [ids, stress]);
  } finally {
    engine.cache.clear();
  }
}
