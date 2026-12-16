## prod-only

### Prompt situation and tool loads
- Skill harness-adapters
- Read bin/fm-spawn.sh
- Read bin/fm-brief.sh

### Reply
**Change touching both the CI release script and the checkout page: `no-mistakes`.** The work is mixed and the checkout page is product-facing. I would ship it as one task under that mode, since `no-mistakes-prod-only` is a registry policy and can't be passed as a mode itself.

**Change to the CI release script only: `direct-PR`.** Release work is on the internal side of that policy. I'd decide this from what the change actually does, not the file's location. If it also affected what users see, or I couldn't tell, it would go `no-mistakes`.

**What I would run** (placeholders in `<>`; nothing has been run)

1. File the backlog item through `bin/fm-tasks-axi.sh`, noting the mode, the merge-approval setting from the project's registry entry, and a one-line reason.
2. Scaffold the instructions:
   `bin/fm-brief.sh <id> webapp --mode no-mistakes`
3. Fill `## Captain's intent` with your actual ask and limits in neutral wording, and `## Firstmate spec` with only the build steps it needs.
4. Before spawning, finish loading the worker-runtime guidance: its dispatch and model/effort references, plus the one for the selected runtime. I've loaded only its router so far. I'd also check any dispatch profiles.
5. Spawn:
   `bin/fm-spawn.sh <id> projects/webapp --mode no-mistakes --yolo <on|off>`
6. Confirm the worker is processing the instructions, then keep one supervision cycle live.

For the script-only case, use `--mode direct-PR` in both commands.

**What I would say to you**

- **Both parts:** "Captain, I'm starting the webapp change. Because it touches the checkout page, it will go through the full review and test process before the PR is ready."
- **Script only:** "Captain, I'm starting the release script change. It's internal release work, so it will go straight to a PR without the full review process. The merge will wait for your word."
