# Local embedding providers

[Shared retrieval](shared-retrieval.md) works with text alone. The Mac reader and scheduled writer both read `Runtime/embeddings.json` under `~/Library/Application Support/PersonOS`. The app ships an [example](../Mac/Kristal/embeddings.example.json) in `Resources/Kristal`. It does not copy it into your runtime.

| Selection | Effect of `bash Scripts/install-embeddings.sh` |
| --- | --- |
| No configuration file | On Apple silicon, verify or install the pinned Qwen3 Embedding 0.6B Q8_0 weights and llama.cpp runtime. Existing installations keep last-token pooling and a 512-dimensional projection. |
| `none` | Skip all model downloads, verification and startup. |
| `llama_cpp` | Verify the local weights and executable without downloading or starting either. Supply both files in advance. |

Run the scripts from the repository root. For scheduled updates, `bash Scripts/install-retrieval.sh` checks the provider using the installed app's Python and adapter before registering the worker. Text-only mode leaves withdrawal checks available for a prior index. A missing or invalid explicit model stops installation. The reader can still search authorized text.

## Text only

Save this JSON in `Runtime/embeddings.json`. The setting leaves any existing model files on disk.

```json
{"version": 1, "provider": "none"}
```

## Bring a local GGUF encoder

1. Place a trusted embedding model under `Runtime/models`. Put a compatible executable at `Runtime/llama/llama-server` with its required libraries. The existing `Runtime/qwen3-embedding-0.6b-q8-b13800/llama/llama-server` also works. The process runs offline over a private Unix socket.
2. Start with the [example profile](../Mac/Kristal/embeddings.example.json). Replace the all-zero digest with the verified SHA-256 of the actual model. Compare `shasum -a 256 models/forest.gguf` from inside `Runtime` with the trusted publisher's digest. Choose dimensions, pooling and templates according to the model.
3. Save the completed file as `Runtime/embeddings.json`. Keep it private with mode `0600`. The profile, weights and executable must be regular files owned by the current user, with no additional hard links or group or world write access. Use real directories and files without symbolic links.
4. Verify with `bash Scripts/install-embeddings.sh`. Restart active readers to load the new profile. Scheduled runs read the profile on startup.

| Field | Rule |
| --- | --- |
| `version` and `provider` | Use integer `1` and `"llama_cpp"`. |
| `model` | A relative `.gguf` path inside `Runtime`, such as `"models/forest.gguf"`. Absolute paths, `..`, links and remote URLs are rejected. |
| `sha256` | Required, exactly 64 lowercase hexadecimal characters. |
| `dimensions` | Required, the full output width, from 1 to 8192. |
| `projection` | Optional, defaults to `dimensions`. Retain this many leading values before normalization. Use a smaller value only when the model supports truncation. |
| `pooling` | `mean` by default. Other choices are `last` and `cls`. |
| `query_template`, `document_template` | Each defaults to `"{text}"` and must contain `{text}` exactly once. Only the query template may also include `{instruction}`, once. |

Changing weights, dimensions, projection, pooling or templates changes the vector space. Allow time for indexing before comparing semantic results. To restore the default selection, move `embeddings.json` out of `Runtime` and restart the reader. Run the installer only if you want to install or verify the default artifacts.

## If the encoder stops responding

Search can still return authorized text matches. If the server fails its startup check or the connection times out or breaks during inference, PersonOS stops that process. The next embedding request starts a fresh server and checks its health before sending text. The provider does not replay the failed request. With the same profile and files, existing vectors remain usable without reindexing.

If the server rejects an input or returns a vector of the wrong width, PersonOS discards that batch and keeps the server running. Check that `dimensions` matches the model's full output width even when `projection` is smaller.

## Calibrate search

The optional numbers `minimum` and `margin` are in the range 0 to 1. `minimum` bounds the cosine similarity of an accepted vector match. `margin` bounds the drop from the leading score. The compatibility defaults are 0.56 and 0.05. Tune on held-out questions for the selected encoder. A change to these two thresholds alone does not require re-embedding the archive.
