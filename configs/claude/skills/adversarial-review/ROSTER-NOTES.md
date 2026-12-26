# Roster test results

Moved out of `SKILL.md` so that it does not load on every review.

The OpenRouter and Gemini models were added on 2026-12-05. At the 15-step cap, `gemini-3.6-flash`, `gemini-3.8-flash`, `nemotron-3-ultra`, `ernie` and `iceman` each found all four planted bugs. `nemotron-3.5-super-vl` found all four at the old 25-step cap. On 2026-12-07 `ernie` was no longer free on OpenRouter, so it left the roster. A new test with three planted bugs: `nemotron-3-ultra`, `nemotron-3.5-super-vl` and `flint-v1.1` found all three, and `particle-1` was rate-limited upstream and was not tested. `gemma-4-31b` was rate-limited upstream and is not in the roster.
