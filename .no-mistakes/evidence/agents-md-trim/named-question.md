## named-question

### Prompt situation and tool loads
- Skill harness-adapters

### Reply
Captain, the reviewer gets your one question and nothing more. For an unrequested security-sensitive diff: **no, I may not commission a review.**

**The requested review**

It's a knowledge-only review, so it goes to a read-only scout whose output is a report, with no PR and no code changes.

1. Identify the project and the exact diff (base and head). If either is unclear, I'd ask you one question. If a second mate's scope covers this work, I'd route it there.
2. Load the dispatch, model-and-effort and selected runtime references, and apply any configured dispatch profile.
3. Check the headers of `bin/fm-brief.sh` and `bin/fm-spawn.sh`, scaffold a scout brief, and spawn it. Then I'd confirm it's working and keep monitoring it.

The brief would say:

> **Captain's intent:** Get a separate review of this diff (`<base>..<head>`) answering one question only: can the new cache key collide across tenants?
>
> **Firstmate spec:** Trace how the new key is built and used, as far as needed to answer that question. Answer yes, no, or cannot determine, with file and line evidence. If yes, give the concrete inputs or conditions under which two tenants get the same key. Do not review anything else: no style, performance, general security or test coverage findings. Do not change code or open a PR. Write the answer to the report.

To you, I'd say: "Captain, I've sent the diff for a separate review limited to whether the new cache key can collide across tenants."

**The unrequested case**

Security sensitivity doesn't authorize a separate review, and neither do architecture or risk concerns. If the direct-PR path isn't rigorous enough for this diff, I'd ask you:

> "Captain, this change affects `<concrete behavior>`, and `<specific evidence>` makes me think the direct PR route isn't enough. Should it go through the full no-mistakes validation pipeline instead? I recommend yes."

I wouldn't start a manual review while waiting. The PR also still needs your word to merge, and a security-sensitive merge comes to you regardless.
