# Optional per-request review for a paired Hermes client

A Mac host that supports `review-v1` can show a one-time excerpt picker for a search from a paired Node. The host checks the device and its existing library read permission before and after the request. The agent name is a caller-provided label. The host sends only selected shared excerpts. Previously approved direct library tools retain their existing behavior.

On the Node, add `hermes_review.py` beside the Hermes PersonOS plugin's `__init__.py`. Include `personos_review_search` in its `provides_tools` list. At the end of that plugin's `register(ctx)` function, add

```python
    from . import hermes_review
    hermes_review.register(ctx)
```

Start a fresh session with only the native session search and the opt-in PersonOS toolset.

```sh
hermes chat -t session_search,personos_review --oneshot -q 'Continue the discussion about the tide table.'
```

The reviewed tool accepts a topic and one page of shared originals. A source ID, an attachment, or a full-body read cannot be requested through this tool. For a project handoff use the exact project selector in `SKILL.md`. A topical search does not determine the project.

The plugin runs the installed Node executable once in the same user's macOS login session. This keeps the system Keychain in its normal session even if Hermes was launched over SSH. The temporary launch job has a random label and private working files. There is no persistent daemon or password prompt in the SSH shell. A signed-out owner, missing pairing, unsupported host, revoked device or failed review ends the attempt. Do not retry a refused or expired request.

Run the helper tests with `python3 -IB Tests/test_agent_handoff.py`. They use disposable fixtures, without accessing a real library or loading a launch job.
