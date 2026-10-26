## Demo corpus for `--selftest` / `--shot` and for running without a feed database. It goes through the same
## scorer and summarizer as real feed entries. (Phase 3 replaces it with the repository over the feed daemon.)
import types, engine/[scorer, summarizer]

type Seed = tuple[title, abstractText, category: string, authors: seq[string]]

const seeds: seq[Seed] = @[
  ("Incremental Static Analysis with Region Inference for Memory Safety in Rust Compilers",
   "Memory safety bugs remain the dominant source of vulnerabilities in systems software. Existing checkers are too slow for continuous integration, e.g. Valgrind costs 20x. We propose a static analysis based on region inference that runs incrementally. The tool integrates with the Rust compiler. Our evaluation on 40 projects shows that it finds 93% of known bugs while being 12x faster than prior work. Source code is available online.",
   "cs.SE cs.PL", @["Jane Smith", "Bob Lee", "Ana Costa", "Wei Zhang"]),
  ("Fuzzing SQLite with Grammar-Aware Mutation",
   "Database engines are hard to test because inputs must be syntactically valid SQL. We introduce a grammar-aware fuzzing approach that mutates parse trees instead of bytes. Applied to SQLite, it found 31 previously unknown bugs, 9 of them in the query planner. It reaches 40% more coverage than AFL++ in 24 hours.",
   "cs.SE cs.DB", @["Li Na", "Tom Becker"]),
  ("A Type System for Gradual Ownership",
   "Ownership types prevent data races but demand whole-program annotations. This paper presents a gradual type system for ownership that lets programmers annotate incrementally. We prove soundness in Coq. Benchmarks show that partially annotated programs run with less than 3% overhead.",
   "cs.PL", @["Maria Gonzalez", "Ken Ito (MIT)"]),
  ("Scaling Laws for Galaxy Rotation Curves",
   "We study the rotation curves of 175 disk galaxies. The baryonic Tully-Fisher relation holds over five decades in mass. Residuals correlate with surface brightness. These findings constrain modified gravity models.",
   "astro-ph.GA", @["P. Hubble", "E. Rubin"]),
  ("Language Models as Program Repair Engines: A Large-Scale Study",
   "Automated program repair has been limited by small search spaces. In this work we evaluate large language models on 2,100 real-world bugs. Models fix 41% of bugs when given failing tests, compared to 18% for the best template-based tool. Prompt design matters more than model size.",
   "cs.SE cs.LG", @["Sara Okafor", "Dmitri Volkov", "Hana Kim"]),
  ("Quantum Annealing for Graph Coloring Instances",
   "Graph coloring is a classic NP-hard problem. We map instances to Ising models and run them on a quantum annealer. Results show no advantage over simulated annealing for graphs above 60 vertices.",
   "quant-ph cs.DS", @["R. Feynman Jr."]),
  ("Zero-Cost Garbage Collection for WebAssembly Modules",
   "WebAssembly lacks native support for managed languages, which forces each runtime to ship its own collector. We propose a collector that reuses the engine's tracing infrastructure through a small host interface. It reduces module size by 35% and pause times by half compared to bundled collectors.",
   "cs.PL cs.OS", @["Elena Petrova", "Jonas Berg", "Priya Nair"]),
  ("Formal Verification of a Distributed Log Compaction Protocol",
   "Log compaction is critical for storage systems, yet subtle races have caused data loss in production. We formalize the protocol in TLA+ and verify safety with a model checker. We found two design bugs that testing had missed. The verified design is now deployed at scale.",
   "cs.DC cs.SE", @["Alan Wu (Microsoft Research)", "Lena Fischer"]),
  ("Symbolic Execution of Embedded Firmware without Hardware",
   "Firmware analysis is difficult because peripherals are absent during testing. We present a symbolic execution engine that models peripheral registers lazily. On 18 firmware images it reaches deep states and finds 6 memory corruptions. The approach needs no manual peripheral models.",
   "cs.CR cs.SE", @["Omar Haddad", "Chloe Martin"]),
  ("Refactoring Legacy COBOL with Semantics-Preserving Transformations",
   "Millions of lines of COBOL still run financial systems. Manual migration is costly and error-prone. We describe a refactoring toolkit that applies semantics-preserving transformations verified by differential testing. Results show that 87% of transformations apply without human review.",
   "cs.SE", @["Giulia Rossi", "Hans Meyer"]),
]

proc sampleCorpus*(count: int, nowUnix: int64, cfg: ScoreConfig): seq[PaperItem] =
  ## `count` papers, newest first. Deterministic.
  for i in 0 ..< count:
    let seed = seeds[(i * 7 + i div 10) mod seeds.len]
    var paper = PaperItem(id: i + 1, title: seed.title, abstractRaw: seed.abstractText, category: seed.category,
                      authors: seed.authors)
    if i >= seeds.len: paper.title = paper.title & " (" & ["Extended", "Revisited", "Part II", "Case Study"][i mod 4] & ")"
    paper.publishedAt = nowUnix - int64(i) * 3 * 3600 - int64(i div 8) * 86400
    paper.arxivId = "26" & $(10 + i div 25) & "." & $(10000 + i * 137 mod 9000)
    if i mod 5 == 2:
      paper.arxivId = ""
      paper.doi = "10.1145/" & $(3_600_000 + i * 31)
    paper.pdfUrl = if i mod 9 == 4: "" else: "https://arxiv.org/pdf/" & paper.arxivId
    paper.relevanceScore = scorePaper(cfg, paper, nowUnix)
    paper.gistSummary = gist(paper.abstractRaw)
    paper.isPdfDownloaded = cfg.shouldVault(paper.relevanceScore) and paper.pdfUrl.len > 0 and i mod 3 != 0
    result.add paper

