# Engineering contract

Every business processing step must be immediately understandable through its naming and structure. Code is written for people who must understand and change it for years. Prefer explicit domain verbs, small concrete functions, narrow module exports and clear transaction boundaries. Avoid opaque generic abstractions and hidden side effects. Keep original text preservation, authorization and atomicity ahead of convenience. Never let a secondary feature interfere with writing or archive integrity.

This repository is experimental code, not authorization to deploy, migrate a real database, transmit private manuscripts, activate billing or open LIVE. Use disposable synthetics only until the relevant release approval. No test credential, fallback identity or test fixture may enter a hosted configuration. Test failures must be reproduced before correction; disclose the exact toolchain, test scope and limitations. All material changes require reviewable commits and regression evidence.

The binding [Code Quality Guide](docs/CODE_QUALITY_GUIDE.md) must be read in full before every task, refactoring or review. Record its definition-of-done checks and any open gates in every work-package report. Track historical deviations in [the prioritized quality backlog](docs/CODE_QUALITY_BACKLOG.md).
